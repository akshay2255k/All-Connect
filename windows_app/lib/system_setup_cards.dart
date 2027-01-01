import 'dart:async';

import 'package:flutter/material.dart';

typedef IpcSender = Future<dynamic> Function(
  Map<String, dynamic> payload, {
  Duration timeout,
});

class WindowsSetupAndUnlockCards extends StatefulWidget {
  final IpcSender sendIpc;
  final void Function(String message) showBanner;
  final bool phoneConnected;

  const WindowsSetupAndUnlockCards({
    super.key,
    required this.sendIpc,
    required this.showBanner,
    required this.phoneConnected,
  });

  @override
  State<WindowsSetupAndUnlockCards> createState() =>
      _WindowsSetupAndUnlockCardsState();
}

class _WindowsSetupAndUnlockCardsState
    extends State<WindowsSetupAndUnlockCards> {
  Map<String, dynamic> _sysStatus = const {};
  Map<String, dynamic> _unlockStatus = const {};
  Map<String, dynamic> _gwStatus = const {};
  bool _loading = true;
  bool _busySetup = false;
  bool _busyReconnectTunnel = false;
  bool _busySyncKeys = false;
  bool _busySaveCreds = false;
  bool _busyEnrollPhone = false;
  bool _obscurePwd = true;
  bool _editingSavedCreds = false;
  String _unlockFeedback = '';
  bool _unlockFeedbackOk = true;
  final List<Timer> _refreshTimers = [];

  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _pwdCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _refreshAll();
  }

  @override
  void dispose() {
    for (final t in _refreshTimers) {
      t.cancel();
    }
    _refreshTimers.clear();
    _userCtrl.dispose();
    _pwdCtrl.dispose();
    super.dispose();
  }

  void _scheduleRefresh(Duration delay) {
    final t = Timer(delay, () {
      if (mounted) {
        unawaited(_refreshAll());
      }
    });
    _refreshTimers.add(t);
  }

  Future<void> _refreshAll() async {
    try {
      final results = await Future.wait<dynamic>([
        widget.sendIpc(
          {'action': 'get_system_setup_status'},
          timeout: const Duration(seconds: 6),
        ),
        widget.sendIpc(
          {'action': 'get_unlock_setup_status'},
          timeout: const Duration(seconds: 6),
        ),
        widget.sendIpc(
          {'action': 'get_status'},
          timeout: const Duration(seconds: 5),
        ),
      ]);
      final sys = results[0];
      final unlock = results[1];
      final gw = results[2];
      if (!mounted) return;
      setState(() {
        if (sys is Map && sys['ok'] == true) {
          _sysStatus = Map<String, dynamic>.from(sys);
        }
        if (unlock is Map && unlock['ok'] == true) {
          _unlockStatus = Map<String, dynamic>.from(unlock);
          final detected = (_unlockStatus['detected_username'] ?? '').toString();
          if (_userCtrl.text.trim().isEmpty && detected.isNotEmpty) {
            _userCtrl.text = detected;
          }
        }
        if (gw is Map && gw['ok'] == true) {
          _gwStatus = Map<String, dynamic>.from(gw);
        }
      });
    } catch (_) {
      // Keep last known state and stop loading spinner in finally.
    } finally {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _reconnectGlobalTunnel() async {
    setState(() => _busyReconnectTunnel = true);
    try {
      final res = await widget.sendIpc(
        {'action': 'reconnect_global_tunnel'},
        timeout: const Duration(seconds: 6),
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Global Cloud tunnel reconnect triggered.';
      widget.showBanner(msg);
      _scheduleRefresh(const Duration(seconds: 2));
      _scheduleRefresh(const Duration(seconds: 5));
    } finally {
      if (mounted) setState(() => _busyReconnectTunnel = false);
    }
  }

  Future<void> _syncUnlockMetadata() async {
    setState(() => _busySyncKeys = true);
    try {
      final res = await widget.sendIpc(
        {'action': 'sync_unlock_metadata'},
        timeout: const Duration(seconds: 10),
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Unlock key sync requested.';
      widget.showBanner(msg);
      _scheduleRefresh(const Duration(seconds: 1));
      _scheduleRefresh(const Duration(seconds: 4));
    } finally {
      if (mounted) setState(() => _busySyncKeys = false);
    }
  }

  Future<void> _runElevatedSystemSetup() async {
    setState(() => _busySetup = true);
    try {
      final res = await widget.sendIpc(
        {'action': 'run_system_setup'},
        timeout: const Duration(seconds: 6),
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Elevated setup launched.';
      widget.showBanner(msg);
      _scheduleRefresh(const Duration(seconds: 4));
      _scheduleRefresh(const Duration(seconds: 9));
    } finally {
      if (mounted) setState(() => _busySetup = false);
    }
  }

  Future<void> _saveCredentials() async {
    final user = _userCtrl.text.trim();
    final pwd = _pwdCtrl.text;
    if (user.isEmpty) {
      setState(() {
        _unlockFeedbackOk = false;
        _unlockFeedback = 'Enter your Windows account username first.';
      });
      return;
    }
    if (pwd.isEmpty) {
      setState(() {
        _unlockFeedbackOk = false;
        _unlockFeedback = 'Enter your Windows login password first.';
      });
      return;
    }
    setState(() {
      _busySaveCreds = true;
      _unlockFeedback = '';
    });
    try {
      final res = await widget.sendIpc(
        {
          'action': 'save_unlock_credentials',
          'username': user,
          'password': pwd,
        },
        timeout: const Duration(seconds: 15),
      );
      if (!mounted) return;
      final ok = res is Map && res['ok'] == true;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Could not save credentials.';
      setState(() {
        _unlockFeedbackOk = ok;
        _unlockFeedback = msg;
        if (ok) {
          _pwdCtrl.clear();
          _editingSavedCreds = false;
        }
      });
      _scheduleRefresh(const Duration(seconds: 2));
    } finally {
      if (mounted) setState(() => _busySaveCreds = false);
    }
  }

  Future<void> _clearCredentials() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset Unlock Vault?'),
        content: const Text(
          'This will clear your saved Windows login credentials from the DPAPI vault. Remote Boot/Lock unlock will be disabled until you re-save them.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Reset / Clear'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busySaveCreds = true);
    try {
      final res = await widget.sendIpc(
        {'action': 'clear_unlock_credentials'},
        timeout: const Duration(seconds: 10),
      );
      if (!mounted) return;
      final ok = res is Map && res['ok'] == true;
      final msg = (res is Map ? res['message']?.toString() : null) ?? 'Done';
      setState(() {
        _unlockFeedbackOk = ok;
        _unlockFeedback = msg;
      });
      _scheduleRefresh(const Duration(seconds: 2));
    } finally {
      if (mounted) setState(() => _busySaveCreds = false);
    }
  }

  Future<void> _triggerPhoneEnroll() async {
    if (_busyEnrollPhone) return;
    setState(() => _busyEnrollPhone = true);
    try {
      final res = await widget.sendIpc(
        {'action': 'trigger_phone_biometric_enroll'},
        timeout: const Duration(seconds: 6),
      );
      if (!mounted) return;
      final msg = (res is Map ? res['message']?.toString() : null) ??
          'Enrollment prompt sent to phone.';
      widget.showBanner(msg);
      _scheduleRefresh(const Duration(seconds: 3));
    } finally {
      if (mounted) setState(() => _busyEnrollPhone = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final credsSaved = _unlockStatus['credentials_saved'] == true;
    final hmacSynced = _unlockStatus['hmac_synced'] == true;
    final needsKeySync = credsSaved && !hmacSynced;
    final phoneEnrolled = _unlockStatus['phone_enrolled'] == true;
    final gwVer = (_gwStatus['gateway_version'] as num?)?.toInt() ?? 0;
    final rawPcId = (_gwStatus['pc_id'] ?? '').toString().trim();
    final shortPcId = rawPcId.length > 14 ? '${rawPcId.substring(0, 14)}…' : rawPcId;
    final tunnelHealth = (_gwStatus['global_tunnel_health'] ?? '').toString();
    final tunnelConnected = tunnelHealth == 'connected';
    final bootReady = (_gwStatus['boot_unlock_ready'] == true) ||
        (_sysStatus['unlock_service'] == true &&
            _sysStatus['credential_provider'] == true &&
            credsSaved);
    final connMode = (_gwStatus['connection_mode'] ?? 'offline').toString();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'SECURITY & SYSTEM SETUP',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.1,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 10),
        // System Setup & Diagnostics Card
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.build_circle_rounded, color: cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'System Setup & Diagnostics',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          'Configure Firewall, Auto-Start, Unlock Service, Credential Provider & Global Cloud in 1 click',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Refresh Diagnostics',
                    onPressed: _refreshAll,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_loading)
                const LinearProgressIndicator(minHeight: 3)
              else ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _statusPill(
                      gwVer >= 2 ? 'Unified Gateway v$gwVer' : 'Gateway Engine',
                      gwVer >= 2,
                    ),
                    _statusPill(
                      tunnelConnected
                          ? 'Cloud Tunnel: Connected'
                          : (tunnelHealth == 'reconnecting'
                              ? 'Cloud Tunnel: Auto-Healing...'
                              : 'Global Cloud'),
                      tunnelConnected,
                    ),
                    _statusPill('Boot Unlock Ready', bootReady),
                    _statusPill('LAN: 100% Strict HMAC', gwVer >= 2),
                    _statusPill(
                      connMode == 'global'
                          ? 'Active: Cloud TLS + HMAC'
                          : 'Cloud: TLS + HMAC',
                      tunnelConnected,
                    ),
                    if (shortPcId.isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: cs.primary.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: cs.primary.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Text(
                          'Device ID: $shortPcId',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),
                    _statusPill('Firewall', _sysStatus['firewall'] == true),
                    _statusPill('Auto-Start', _sysStatus['autostart'] == true),
                    _statusPill(
                      'Unlock Service',
                      _sysStatus['unlock_service'] == true,
                    ),
                    _statusPill(
                      'Credential Provider',
                      _sysStatus['credential_provider'] == true,
                    ),
                    _statusPill(
                      'Win11 Sign-In',
                      _sysStatus.isNotEmpty && _sysStatus['windows_hello_ready'] == true,
                    ),
                    _statusPill('Virtual Camera', _sysStatus['vcam_ready'] == true),
                    _statusPill('Share Sheet', _sysStatus['share_target'] == true),
                    if (needsKeySync) _statusPill('Unlock Keys Unsynced', false),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (needsKeySync)
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFD97706),
                        foregroundColor: Colors.white,
                      ),
                      onPressed: _busySyncKeys ? null : _syncUnlockMetadata,
                      icon: const Icon(Icons.key_rounded, size: 18),
                      label: Text(
                        _busySyncKeys
                            ? 'Syncing Keys...'
                            : 'Sync Unlock Keys (Admin)',
                      ),
                    ),
                  FilledButton.icon(
                    onPressed: _busySetup ? null : _runElevatedSystemSetup,
                    icon: const Icon(Icons.admin_panel_settings_rounded, size: 18),
                    label: Text(
                      _busySetup
                          ? 'Running Setup...'
                          : 'Complete System Setup (Admin)',
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed:
                        _busyReconnectTunnel ? null : _reconnectGlobalTunnel,
                    icon: const Icon(Icons.cloud_sync_rounded, size: 18),
                    label: Text(
                      _busyReconnectTunnel
                          ? 'Reconnecting Tunnel...'
                          : 'Reconnect Tunnel',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (credsSaved && !_editingSavedCreds) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF22C55E).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: const Color(0xFF22C55E).withValues(alpha: 0.38),
              ),
            ),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Icon(
                  Icons.verified_user_rounded,
                  color: Color(0xFF22C55E),
                  size: 18,
                ),
                Text(
                  'DPAPI Vault Ready',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: cs.onSurface,
                  ),
                ),
                if (widget.phoneConnected && !phoneEnrolled)
                  OutlinedButton.icon(
                    onPressed: _busyEnrollPhone ? null : _triggerPhoneEnroll,
                    icon: const Icon(Icons.phonelink_lock_rounded, size: 16),
                    label: Text(_busyEnrollPhone ? 'Sending...' : 'Enroll Connected Phone'),
                  ),
                OutlinedButton.icon(
                  onPressed: () => setState(() => _editingSavedCreds = true),
                  icon: const Icon(Icons.password_rounded, size: 16),
                  label: const Text('Update Password'),
                ),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  onPressed: _busySaveCreds ? null : _clearCredentials,
                  icon: const Icon(Icons.delete_outline_rounded, size: 16),
                  label: const Text('Reset / Clear'),
                ),
              ],
            ),
          ),
        ],
        if (!credsSaved || _editingSavedCreds) ...[
          const SizedBox(height: 14),
          // Fingerprint Boot/Lock Unlock Setup Card (hidden once configured unless editing)
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: credsSaved
                  ? const Color(0xFF22C55E).withValues(alpha: 0.45)
                  : cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.fingerprint_rounded,
                    color: Color(0xFF00D2B8),
                    size: 22,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Fingerprint Boot / Lock Unlock Setup',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: cs.onSurface,
                          ),
                        ),
                        Text(
                          credsSaved
                              ? 'Credentials encrypted with Windows DPAPI — Ready for Fingerprint Unlock'
                              : 'Save your Windows login password once to enable remote Boot & Lock Screen unlock',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: credsSaved
                                ? const Color(0xFF22C55E)
                                : cs.onSurfaceVariant,
                            fontWeight:
                                credsSaved ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _statusPill('DPAPI Vault', credsSaved),
                ],
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _userCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Windows Account',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _pwdCtrl,
                      obscureText: _obscurePwd,
                      decoration: InputDecoration(
                        labelText: 'Windows Login Password',
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          onPressed: () =>
                              setState(() => _obscurePwd = !_obscurePwd),
                          icon: Icon(
                            _obscurePwd
                                ? Icons.visibility_rounded
                                : Icons.visibility_off_rounded,
                            size: 18,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              if (_unlockFeedback.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  _unlockFeedback,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: _unlockFeedbackOk
                        ? const Color(0xFF22C55E)
                        : const Color(0xFFEF4444),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF00D2B8),
                      foregroundColor: const Color(0xFF061311),
                    ),
                    onPressed: _busySaveCreds ? null : _saveCredentials,
                    icon: const Icon(Icons.lock_open_rounded, size: 17),
                    label: Text(
                      _busySaveCreds
                          ? 'Verifying...'
                          : 'Save & Enable Fingerprint Unlock',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (widget.phoneConnected && !phoneEnrolled)
                    OutlinedButton.icon(
                      onPressed: _busyEnrollPhone ? null : _triggerPhoneEnroll,
                      icon: const Icon(Icons.phonelink_lock_rounded, size: 17),
                      label: Text(_busyEnrollPhone ? 'Sending...' : 'Enroll Connected Phone'),
                    ),
                  if (credsSaved)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                      ),
                      onPressed: _busySaveCreds ? null : _clearCredentials,
                      icon: const Icon(Icons.delete_outline_rounded, size: 17),
                      label: const Text('Reset / Clear'),
                    ),
                  if (_editingSavedCreds)
                    TextButton(
                      onPressed: () => setState(() => _editingSavedCreds = false),
                      child: const Text('Cancel'),
                    ),
                ],
              ),
            ],
          ),
        ),
        ],
      ],
    );
  }

  Widget _statusPill(String label, bool ok) {
    final color = ok ? const Color(0xFF22C55E) : const Color(0xFFF59E0B);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ok ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}
