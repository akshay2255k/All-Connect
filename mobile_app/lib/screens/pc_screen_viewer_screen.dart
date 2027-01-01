import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../services/connection_service.dart';

enum _PcTouchMode { tap, drag, scroll, panZoom }

class PcScreenViewerScreen extends StatefulWidget {
  final ConnectionService connection;

  const PcScreenViewerScreen({super.key, required this.connection});

  @override
  State<PcScreenViewerScreen> createState() => _PcScreenViewerScreenState();
}

class _PcScreenViewerScreenState extends State<PcScreenViewerScreen> {
  static const String _sentinel = '\u200B';

  final TransformationController _transformController =
      TransformationController();
  final TextEditingController _keyController =
      TextEditingController(text: _sentinel);
  final FocusNode _keyFocusNode = FocusNode();

  _PcTouchMode _mode = _PcTouchMode.tap;
  bool _isLandscape = false;
  bool _disposed = false;
  bool _syncingCinema = false;
  Offset? _lastDragNorm;
  bool _hdQuality = true;
  bool _hudVisible = true;
  bool _keyboardOpen = false;
  bool _updatingInput = false;
  String _lastSyncedText = '';

  // VLC 4K Cinema State
  Player? _vlcPlayer;
  VideoController? _vlcController;
  Future<void>? _vlcInitFuture;
  String _vlcConfiguredReadahead = '';
  StreamSubscription<bool>? _vlcPlayingSub;
  StreamSubscription<Duration>? _vlcPosSub;
  StreamSubscription<Duration>? _vlcDurSub;
  StreamSubscription<bool>? _vlcBufferingSub;
  bool _vlcCinemaAttached = false;
  bool _userForcedDesktop = false;
  bool _dismissedNotice = false;
  String _loadedVlcUrl = '';
  String _activeCinemaKey = '';
  String _resolvingCinemaKey = '';
  String _lastRemoteVlcState = '';
  String _selectedSubUrl = '';
  List<Map<String, String>> _resolvedSubtitles = const [];
  StreamSubscription<String>? _vlcErrorSub;
  DateTime _lastCinemaRecoverAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _playerPlaying = false;
  bool _playerBuffering = false;
  Duration _playerPos = Duration.zero;
  Duration _playerDur = Duration.zero;
  bool _isScrubbing = false;
  double _scrubSeconds = 0.0;
  bool _cinemaTouchLocked = false;
  bool _unlockBusy = false;

  Offset? _lastTapDownLocal;
  Offset? _doubleTapDownLocal;
  Offset? _tapIndicatorNorm;
  Color _tapIndicatorColor = const Color(0xFF00D2B8);
  Timer? _indicatorTimer;

  DateTime _lastMoveSent = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastScrollSent = DateTime.fromMillisecondsSinceEpoch(0);
  double _scrollAccum = 0.0;
  Future<void> _sendChain = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _resetInputController();
    SystemChrome.setPreferredOrientations(const [
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    widget.connection.addListener(_onConnectionUpdated);
    widget.connection.startPcScreenStream(
      maxWidth: _hdQuality ? 1280 : 854,
      quality: _hdQuality ? 62 : 48,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _isLandscape = MediaQuery.of(context).orientation == Orientation.landscape;
      _syncVlcCinema();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _indicatorTimer?.cancel();
    widget.connection.removeListener(_onConnectionUpdated);
    _vlcPlayingSub?.cancel();
    _vlcPosSub?.cancel();
    _vlcDurSub?.cancel();
    _vlcBufferingSub?.cancel();
    _vlcErrorSub?.cancel();
    if (_vlcCinemaAttached) {
      unawaited(widget.connection.detachVlcCinema());
    }
    unawaited(_vlcPlayer?.dispose());
    _vlcPlayer = null;
    _vlcController = null;
    widget.connection.stopPcScreenStream();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations(const []);
    _transformController.dispose();
    _keyController.dispose();
    _keyFocusNode.dispose();
    super.dispose();
  }

  void _onConnectionUpdated() {
    if (!mounted) return;
    _syncVlcCinema();
  }

  Future<void> _ensureVlcPlayer() async {
    final desiredReadahead =
        widget.connection.connectionMode == 'global' ? '35' : '20';
    if (_vlcPlayer != null) {
      if (_vlcInitFuture != null) {
        await _vlcInitFuture;
      }
      final existingPlatform = _vlcPlayer?.platform;
      if (existingPlatform is NativePlayer &&
          _vlcConfiguredReadahead != desiredReadahead) {
        _vlcConfiguredReadahead = desiredReadahead;
        try {
          await existingPlatform.setProperty(
            'demuxer-readahead-secs',
            desiredReadahead,
          );
        } catch (_) {}
      }
      return;
    }

    _vlcInitFuture ??= _initVlcPlayerInternal(desiredReadahead).catchError((Object e) {
      _vlcInitFuture = null;
      throw e;
    });
    await _vlcInitFuture;
  }

  Future<void> _initVlcPlayerInternal(String readaheadSecs) async {
    final player = Player(
      configuration: const PlayerConfiguration(
        bufferSize: 48 * 1024 * 1024, // 48 MB lookahead buffer for smooth 4K playback
      ),
    );
    _vlcPlayer = player;

    final controller = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
      ),
    );
    _vlcController = controller;

    final platform = player.platform;
    if (platform is NativePlayer) {
      // Create VideoController first so custom hwdec/sync overrides stay applied
      Future<void> safeSetProp(String k, String v) async {
        if (!mounted || _disposed) return;
        await platform.setProperty(k, v);
      }

      await safeSetProp('hwdec', 'mediacodec,mediacodec-copy,auto-safe');
      await safeSetProp('vd-lavc-fast', 'yes');
      await safeSetProp('framedrop', 'vo');
      await safeSetProp('video-sync', 'audio');
      await safeSetProp('cache', 'yes');
      await safeSetProp('demuxer-max-bytes', '48000000');
      await safeSetProp('demuxer-max-back-bytes', '16000000');
      _vlcConfiguredReadahead = readaheadSecs;
      await safeSetProp('demuxer-readahead-secs', readaheadSecs);
      await safeSetProp(
        'stream-lavf-o',
        'reconnect=1,reconnect_streamed=1,reconnect_delay_max=3',
      );
      await safeSetProp('network-timeout', '15');
    }

    if (!mounted || _disposed) {
      if (identical(_vlcPlayer, player)) {
        _vlcController = null;
        _vlcPlayer = null;
        unawaited(player.dispose());
      }
      return;
    }

    _vlcPlayingSub = player.stream.playing.listen((v) {
      if (mounted) setState(() => _playerPlaying = v);
    });
    _vlcBufferingSub = player.stream.buffering.listen((v) {
      if (mounted) setState(() => _playerBuffering = v);
    });
    _vlcPosSub = player.stream.position.listen((d) {
      if (mounted && !_isScrubbing) setState(() => _playerPos = d);
    });
    _vlcDurSub = player.stream.duration.listen((d) {
      if (mounted) setState(() => _playerDur = d);
    });
    _vlcErrorSub = player.stream.error.listen((err) {
      if (!mounted || !_vlcCinemaAttached || _loadedVlcUrl.isEmpty) return;
      final lower = err.toLowerCase().trim();
      if (lower.isEmpty ||
          lower.contains('subtitle') ||
          lower.contains('subrip') ||
          lower.contains('font') ||
          lower.contains('warning') ||
          lower.contains('deprecated')) {
        return;
      }
      final isStreamFailure = lower.contains('failed to open') ||
          lower.contains('could not open') ||
          lower.contains('unable to open') ||
          lower.contains('403') ||
          lower.contains('401') ||
          lower.contains('404') ||
          lower.contains('502') ||
          lower.contains('503') ||
          lower.contains('timeout') ||
          lower.contains('timed out') ||
          lower.contains('connection') ||
          lower.contains('broken pipe') ||
          lower.contains('reset by peer') ||
          lower.contains('network') ||
          lower.contains('io error') ||
          lower.contains('error reading');
      if (!isStreamFailure) return;
      final now = DateTime.now();
      if (now.difference(_lastCinemaRecoverAt).inSeconds < 5) return;
      _lastCinemaRecoverAt = now;
      final resumePos = _playerPos;
      final curUrl = _loadedVlcUrl;
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 1500), () async {
          if (!mounted ||
              !_vlcCinemaAttached ||
              _loadedVlcUrl != curUrl ||
              widget.connection.vlcCinemaState == 'paused') {
            return;
          }
          await _ensureVlcPlayer();
          if (!mounted || !_vlcCinemaAttached) return;
          final resolved = await widget.connection.resolveSignedCinemaMedia(
            forceRefresh: true,
          );
          if (!mounted || !_vlcCinemaAttached) return;
          final nextUrl =
              resolved.streamUrl.isNotEmpty ? resolved.streamUrl : curUrl;
          _loadedVlcUrl = nextUrl;
          if (resolved.subtitles.isNotEmpty) {
            _resolvedSubtitles = resolved.subtitles;
          }
          await _vlcPlayer?.open(
            Media(nextUrl, start: resumePos),
            play: widget.connection.vlcCinemaState != 'paused',
          );
          if (_selectedSubUrl.isNotEmpty && _resolvedSubtitles.isNotEmpty) {
            final sub = _resolvedSubtitles.first;
            final newSubUrl = sub['url'] ?? '';
            if (newSubUrl.isNotEmpty) {
              _selectedSubUrl = newSubUrl;
              await Future<void>.delayed(const Duration(milliseconds: 450));
              if (mounted && _loadedVlcUrl == nextUrl) {
                await _vlcPlayer?.setSubtitleTrack(
                  SubtitleTrack.uri(newSubUrl, title: sub['name']),
                );
              }
            }
          }
        }),
      );
    });

    if (mounted) setState(() {});
  }

  void _syncVlcCinema() {
    if (_syncingCinema || _disposed) return;
    _syncingCinema = true;
    try {
    final c = widget.connection;
    final streamUrl = c.activeVlcCinemaStreamUrl;
    final cinemaReady = c.isOnline &&
        c.toggles['vlc_cinema_mode'] != false &&
        c.vlcCinemaActive &&
        streamUrl.isNotEmpty;

    if (!cinemaReady) {
      _userForcedDesktop = false;
    }

    final shouldCinema = cinemaReady && !_userForcedDesktop;

    if (shouldCinema) {
      unawaited(_ensureVlcPlayer());
      if (!_vlcCinemaAttached) {
        _vlcCinemaAttached = true;
        c.attachVlcCinema();
        c.stopPcScreenStream();
      }
      final cinemaKey = '${c.connectionMode}|${c.vlcCinemaMediaId}|$streamUrl';
      if (_activeCinemaKey != cinemaKey && _resolvingCinemaKey != cinemaKey) {
        _resolvingCinemaKey = cinemaKey;
        final initialStartMs =
            (_playerPos > Duration.zero && _loadedVlcUrl.isNotEmpty)
                ? _playerPos.inMilliseconds
                : (c.vlcCinemaTimeSec * 1000).round().clamp(0, 86400000);
        final shouldPlay = c.vlcCinemaState != 'paused';
        unawaited(() async {
          try {
            await _ensureVlcPlayer();
            final resolved = await c.resolveSignedCinemaMedia();
            if (!mounted || !c.isOnline || _userForcedDesktop || !c.vlcCinemaActive) {
              return;
            }
            final targetUrl =
                resolved.streamUrl.isNotEmpty ? resolved.streamUrl : streamUrl;
            final subsSnapshot = resolved.subtitles.isNotEmpty
                ? resolved.subtitles
                : List<Map<String, String>>.from(c.vlcCinemaSubtitles);
            _resolvedSubtitles = subsSnapshot;
            if (_loadedVlcUrl != targetUrl) {
              _selectedSubUrl = '';
              _lastRemoteVlcState = c.vlcCinemaState;
              await _vlcPlayer?.open(
                Media(targetUrl, start: Duration(milliseconds: initialStartMs)),
                play: shouldPlay,
              );
              _loadedVlcUrl = targetUrl;
              _activeCinemaKey = cinemaKey;
              if (subsSnapshot.isNotEmpty && mounted && _loadedVlcUrl == targetUrl) {
                await Future<void>.delayed(const Duration(milliseconds: 450));
                if (mounted &&
                    _loadedVlcUrl == targetUrl &&
                    _selectedSubUrl.isEmpty) {
                  final first = subsSnapshot.first;
                  _selectedSubUrl = first['url'] ?? '';
                  if (_selectedSubUrl.isNotEmpty) {
                    await _vlcPlayer?.setSubtitleTrack(
                      SubtitleTrack.uri(_selectedSubUrl, title: first['name']),
                    );
                  }
                }
              }
            }
          } finally {
            if (_resolvingCinemaKey == cinemaKey) {
              _resolvingCinemaKey = '';
            }
          }
        }());
      } else if (_lastRemoteVlcState != c.vlcCinemaState) {
        _lastRemoteVlcState = c.vlcCinemaState;
        if (c.vlcCinemaState == 'paused') {
          unawaited(_vlcPlayer?.pause());
        } else if (c.vlcCinemaState == 'playing') {
          unawaited(_vlcPlayer?.play());
        }
      }
      if (mounted) setState(() {});
    } else {
      if (_vlcCinemaAttached) {
        _vlcCinemaAttached = false;
        unawaited(_vlcPlayer?.pause());
        c.detachVlcCinema();
        c.startPcScreenStream(
          maxWidth: _hdQuality ? 1280 : 854,
          quality: _hdQuality ? 62 : 48,
        );
        if (mounted) setState(() {});
      }
      if (!cinemaReady && (_loadedVlcUrl.isNotEmpty || _activeCinemaKey.isNotEmpty)) {
        _loadedVlcUrl = '';
        _activeCinemaKey = '';
        _resolvingCinemaKey = '';
        _resolvedSubtitles = const [];
        _lastRemoteVlcState = '';
        unawaited(_vlcPlayer?.stop());
      }
    }
    } finally {
      _syncingCinema = false;
    }
  }

  String _formatDuration(Duration d) {
    final total = d.inSeconds.clamp(0, 359999);
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '';
    final gb = bytes / (1024 * 1024 * 1024);
    if (gb >= 1.0) return '${gb.toStringAsFixed(1)} GB';
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(0)} MB';
  }

  Future<void> _toggleCinemaPlayPause() async {
    final player = _vlcPlayer;
    if (player == null) return;
    if (_playerPlaying) {
      _lastRemoteVlcState = 'paused';
      await player.pause();
      await widget.connection.sendVlcCinemaCommand('pause');
    } else {
      _lastRemoteVlcState = 'playing';
      await player.play();
      await widget.connection.sendVlcCinemaCommand('play');
    }
  }

  Future<void> _seekCinemaBy(int deltaSec) async {
    final durSec = _playerDur.inSeconds > 0
        ? _playerDur.inSeconds
        : widget.connection.vlcCinemaDurationSec.round();
    final curSec = _playerPos.inSeconds;
    final target = (curSec + deltaSec).clamp(0, durSec > 0 ? durSec : 86400);
    await _vlcPlayer?.seek(Duration(seconds: target));
    await widget.connection.sendVlcCinemaCommand('seek', val: target);
  }

  Future<void> _openAudioSubtitleSheet() async {
    final player = _vlcPlayer;
    if (player == null) return;
    final tracks = player.state.tracks;
    final curAudio = player.state.track.audio;
    final curSub = player.state.track.subtitle;
    final extSubs = _resolvedSubtitles.isNotEmpty
        ? _resolvedSubtitles
        : widget.connection.vlcCinemaSubtitles;

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF131B2E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final audioTracks =
            tracks.audio.where((a) => a.id != 'auto' && a.id != 'no').toList();
        final embeddedSubs =
            tracks.subtitle.where((s) => s.id != 'auto' && s.id != 'no').toList();

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'Audio Track',
                    style: TextStyle(
                      color: Color(0xFF00D2B8),
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (audioTracks.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        'Default original audio track',
                        style: TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    )
                  else
                    for (final a in audioTracks)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          curAudio.id == a.id
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          color: const Color(0xFF00D2B8),
                          size: 18,
                        ),
                        title: Text(
                          '${(a.title != null && a.title!.trim().isNotEmpty) ? a.title! : ((a.language != null && a.language!.trim().isNotEmpty) ? a.language! : "Track ${a.id}")} ${a.channels != null ? "(${a.channels})" : ""}',
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                        onTap: () {
                          player.setAudioTrack(a);
                          Navigator.pop(ctx);
                        },
                      ),
                  const Divider(color: Colors.white12, height: 20),
                  const Text(
                    'Subtitles',
                    style: TextStyle(
                      color: Color(0xFF00D2B8),
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 6),
                  ListTile(
                    dense: true,
                    leading: Icon(
                      curSub.id == 'no' && _selectedSubUrl.isEmpty
                          ? Icons.radio_button_checked
                          : Icons.radio_button_off,
                      color: const Color(0xFF00D2B8),
                      size: 18,
                    ),
                    title: const Text(
                      'Off',
                      style: TextStyle(color: Colors.white, fontSize: 13),
                    ),
                    onTap: () {
                      setState(() => _selectedSubUrl = '');
                      player.setSubtitleTrack(SubtitleTrack.no());
                      Navigator.pop(ctx);
                    },
                  ),
                  for (final ext in extSubs)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        _selectedSubUrl == ext['url']
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: const Color(0xFF00D2B8),
                        size: 18,
                      ),
                      title: Text(
                        ext['name'] ?? 'External Subtitle',
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'External sidecar',
                        style: TextStyle(color: Colors.white54, fontSize: 10.5),
                      ),
                      onTap: () {
                        final u = ext['url'] ?? '';
                        setState(() => _selectedSubUrl = u);
                        if (u.isNotEmpty) {
                          player.setSubtitleTrack(
                            SubtitleTrack.uri(u, title: ext['name']),
                          );
                        }
                        Navigator.pop(ctx);
                      },
                    ),
                  for (final s in embeddedSubs)
                    ListTile(
                      dense: true,
                      leading: Icon(
                        _selectedSubUrl.isEmpty && curSub.id == s.id
                            ? Icons.radio_button_checked
                            : Icons.radio_button_off,
                        color: const Color(0xFF00D2B8),
                        size: 18,
                      ),
                      title: Text(
                        (s.title != null && s.title!.trim().isNotEmpty)
                            ? s.title!
                            : ((s.language != null && s.language!.trim().isNotEmpty)
                                ? s.language!
                                : 'Embedded Track ${s.id}'),
                        style: const TextStyle(color: Colors.white, fontSize: 13),
                      ),
                      subtitle: const Text(
                        'Embedded in video',
                        style: TextStyle(color: Colors.white54, fontSize: 10.5),
                      ),
                      onTap: () {
                        setState(() => _selectedSubUrl = '');
                        player.setSubtitleTrack(s);
                        Navigator.pop(ctx);
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  void _applyOrientation({required bool landscape}) {
    _isLandscape = landscape;
    if (landscape) {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }

  void _toggleOrientation() {
    setState(() {
      _applyOrientation(landscape: !_isLandscape);
    });
  }

  void _toggleQuality() {
    setState(() {
      _hdQuality = !_hdQuality;
    });
    widget.connection.startPcScreenStream(
      maxWidth: _hdQuality ? 1280 : 854,
      quality: _hdQuality ? 62 : 48,
    );
  }

  void _resetZoom() {
    _transformController.value = Matrix4.identity();
  }

  void _showTapFeedback(double nx, double ny, {bool right = false}) {
    _indicatorTimer?.cancel();
    setState(() {
      _tapIndicatorNorm = Offset(nx, ny);
      _tapIndicatorColor =
          right ? const Color(0xFFF59E0B) : const Color(0xFF00D2B8);
    });
    _indicatorTimer = Timer(const Duration(milliseconds: 360), () {
      if (mounted) {
        setState(() => _tapIndicatorNorm = null);
      }
    });
  }

  (double, double) _normalize(Offset localPos, Size boxSize) {
    final w = boxSize.width <= 1 ? 1.0 : boxSize.width;
    final h = boxSize.height <= 1 ? 1.0 : boxSize.height;
    return (
      (localPos.dx / w).clamp(0.0, 1.0),
      (localPos.dy / h).clamp(0.0, 1.0),
    );
  }

  void _enqueueInput(Future<void> Function() task) {
    _sendChain = _sendChain.then((_) => task()).catchError((_) {});
  }

  void _resetInputController() {
    _updatingInput = true;
    _keyController.value = const TextEditingValue(
      text: _sentinel,
      selection: TextSelection.collapsed(offset: 1),
    );
    _updatingInput = false;
  }

  void _onKeyboardChanged(String value) {
    if (_updatingInput) return;

    if (value.isEmpty && _lastSyncedText.isEmpty) {
      _enqueueInput(
        () => widget.connection.sendPcScreenInput({
          'cmd': 'key',
          'key': 'backspace',
        }),
      );
      _resetInputController();
      return;
    }

    final newText = value.startsWith(_sentinel)
        ? value.substring(1)
        : value.replaceAll(_sentinel, '');

    final oldRunes = _lastSyncedText.runes.toList();
    final newRunes = newText.runes.toList();

    int common = 0;
    final minLen =
        oldRunes.length < newRunes.length ? oldRunes.length : newRunes.length;
    while (common < minLen && oldRunes[common] == newRunes[common]) {
      common++;
    }

    final backspaces = oldRunes.length - common;
    final added = String.fromCharCodes(newRunes.sublist(common));
    _lastSyncedText = newText;

    if (backspaces > 0 || added.isNotEmpty) {
      _enqueueInput(() async {
        for (int i = 0; i < backspaces; i++) {
          await widget.connection.sendPcScreenInput({
            'cmd': 'key',
            'key': 'backspace',
          });
        }
        if (added.isNotEmpty) {
          await widget.connection.sendPcScreenInput({
            'cmd': 'text',
            'text': added,
          });
        }
      });
    }

    if (!value.startsWith(_sentinel)) {
      _updatingInput = true;
      final restored = '$_sentinel$newText';
      _keyController.value = TextEditingValue(
        text: restored,
        selection: TextSelection.collapsed(offset: restored.length),
      );
      _updatingInput = false;
    }
  }

  void _toggleKeyboard() {
    setState(() {
      _keyboardOpen = !_keyboardOpen;
    });
    if (_keyboardOpen) {
      _lastSyncedText = '';
      _resetInputController();
      Future<void>.delayed(const Duration(milliseconds: 60), () {
        if (mounted) _keyFocusNode.requestFocus();
      });
    } else {
      _keyFocusNode.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.connection,
      builder: (context, _) {
        final pc = widget.connection.pairedPc;
        final isOnline = widget.connection.isOnline;
        final modeLabel = widget.connection.connectionMode == 'global'
            ? 'Global Cloud'
            : 'Local Wi-Fi';
        final aspect = widget.connection.pcScreenWidth > 0 &&
                widget.connection.pcScreenHeight > 0
            ? widget.connection.pcScreenWidth /
                widget.connection.pcScreenHeight
            : 16 / 9;

        if (_vlcCinemaAttached && _vlcController != null) {
          return _buildCinemaScaffold(context);
        }

        final showVlcRestartNotice =
            !_dismissedNotice && widget.connection.vlcNeedsRestart;
        final canJumpCinema = widget.connection.isOnline &&
            widget.connection.toggles['vlc_cinema_mode'] != false &&
            widget.connection.vlcCinemaActive &&
            widget.connection.activeVlcCinemaStreamUrl.isNotEmpty;

        return Scaffold(
          backgroundColor: Colors.black,
          resizeToAvoidBottomInset: true,
          body: Stack(
            children: [
              Positioned.fill(
                child: ValueListenableBuilder<Uint8List?>(
                  valueListenable: widget.connection.pcScreenFrameNotifier,
                  builder: (context, frameBytes, _) {
                    if (frameBytes == null) {
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const CircularProgressIndicator(
                              color: Color(0xFF00D2B8),
                            ),
                            const SizedBox(height: 16),
                            Text(
                              widget.connection.pcScreenStatusMessage.isNotEmpty
                                  ? widget.connection.pcScreenStatusMessage
                                  : 'Connecting to ${pc?.pcName ?? "Laptop"}...',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13.5,
                              ),
                            ),
                            if (!isOnline) ...[
                              const SizedBox(height: 12),
                              OutlinedButton(
                                onPressed: () =>
                                    widget.connection.startPcScreenStream(
                                  maxWidth: _hdQuality ? 1280 : 854,
                                  quality: _hdQuality ? 62 : 48,
                                ),
                                child: const Text('Retry'),
                              ),
                            ],
                          ],
                        ),
                      );
                    }

                    return InteractiveViewer(
                      transformationController: _transformController,
                      minScale: 1.0,
                      maxScale: 4.5,
                      panEnabled: _mode == _PcTouchMode.panZoom,
                      scaleEnabled: _mode == _PcTouchMode.panZoom || _mode == _PcTouchMode.tap,
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: aspect,
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final boxSize = Size(
                                constraints.maxWidth,
                                constraints.maxHeight,
                              );
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapDown: _mode == _PcTouchMode.tap
                                    ? (d) => _lastTapDownLocal = d.localPosition
                                    : null,
                                onTap: _mode == _PcTouchMode.tap
                                    ? () {
                                        final pos = _lastTapDownLocal;
                                        if (pos == null) return;
                                        final (nx, ny) =
                                            _normalize(pos, boxSize);
                                        HapticFeedback.selectionClick();
                                        _showTapFeedback(nx, ny);
                                        widget.connection.sendPcScreenInput({
                                          'cmd': 'tap',
                                          'nx': nx,
                                          'ny': ny,
                                          'button': 'left',
                                          'double': false,
                                        });
                                      }
                                    : null,
                                onDoubleTapDown: _mode == _PcTouchMode.tap
                                    ? (d) =>
                                        _doubleTapDownLocal = d.localPosition
                                    : null,
                                onDoubleTap: _mode == _PcTouchMode.tap
                                    ? () {
                                        final pos = _doubleTapDownLocal ??
                                            _lastTapDownLocal;
                                        if (pos == null) return;
                                        final (nx, ny) =
                                            _normalize(pos, boxSize);
                                        HapticFeedback.lightImpact();
                                        _showTapFeedback(nx, ny);
                                        widget.connection.sendPcScreenInput({
                                          'cmd': 'tap',
                                          'nx': nx,
                                          'ny': ny,
                                          'button': 'left',
                                          'double': true,
                                        });
                                      }
                                    : null,
                                onLongPressStart: _mode == _PcTouchMode.tap
                                    ? (d) {
                                        final (nx, ny) = _normalize(
                                            d.localPosition, boxSize);
                                        HapticFeedback.mediumImpact();
                                        _showTapFeedback(nx, ny, right: true);
                                        widget.connection.sendPcScreenInput({
                                          'cmd': 'tap',
                                          'nx': nx,
                                          'ny': ny,
                                          'button': 'right',
                                          'double': false,
                                        });
                                      }
                                    : null,
                                onPanStart: _mode == _PcTouchMode.drag ||
                                        _mode == _PcTouchMode.scroll
                                    ? (d) {
                                        if (_mode == _PcTouchMode.drag) {
                                          final (nx, ny) = _normalize(
                                              d.localPosition, boxSize);
                                          _lastDragNorm = Offset(nx, ny);
                                          HapticFeedback.selectionClick();
                                          widget.connection.sendPcScreenInput({
                                            'cmd': 'mouse_button',
                                            'nx': nx,
                                            'ny': ny,
                                            'button': 'left',
                                            'state': 'down',
                                          });
                                        } else {
                                          _scrollAccum = 0.0;
                                        }
                                      }
                                    : null,
                                onPanUpdate: _mode == _PcTouchMode.drag ||
                                        _mode == _PcTouchMode.scroll
                                    ? (d) {
                                        final (nx, ny) = _normalize(
                                            d.localPosition, boxSize);
                                        if (_mode == _PcTouchMode.drag) {
                                          _lastDragNorm = Offset(nx, ny);
                                          final now = DateTime.now();
                                          if (now
                                                  .difference(_lastMoveSent)
                                                  .inMilliseconds >=
                                              20) {
                                            _lastMoveSent = now;
                                            widget.connection
                                                .sendPcScreenInput({
                                              'cmd': 'move',
                                              'nx': nx,
                                              'ny': ny,
                                            });
                                          }
                                        } else {
                                          _scrollAccum += d.delta.dy;
                                          final now = DateTime.now();
                                          if (_scrollAccum.abs() >= 16.0 &&
                                              now
                                                      .difference(_lastScrollSent)
                                                      .inMilliseconds >=
                                                  24) {
                                            final steps =
                                                (_scrollAccum / 16.0).truncate();
                                            _scrollAccum -= steps * 16.0;
                                            _lastScrollSent = now;
                                            widget.connection
                                                .sendPcScreenInput({
                                              'cmd': 'scroll',
                                              'nx': nx,
                                              'ny': ny,
                                              'delta': (steps * 120)
                                                  .clamp(-600, 600),
                                            });
                                          }
                                        }
                                      }
                                    : null,
                                onPanEnd: _mode == _PcTouchMode.drag
                                    ? (_) {
                                        final endPos = _lastDragNorm;
                                        _lastDragNorm = null;
                                        if (endPos == null) return;
                                        widget.connection.sendPcScreenInput({
                                          'cmd': 'mouse_button',
                                          'nx': endPos.dx,
                                          'ny': endPos.dy,
                                          'button': 'left',
                                          'state': 'up',
                                        });
                                      }
                                    : null,
                                onPanCancel: _mode == _PcTouchMode.drag
                                    ? () {
                                        final endPos = _lastDragNorm;
                                        _lastDragNorm = null;
                                        if (endPos == null) return;
                                        widget.connection.sendPcScreenInput({
                                          'cmd': 'mouse_button',
                                          'nx': endPos.dx,
                                          'ny': endPos.dy,
                                          'button': 'left',
                                          'state': 'up',
                                        });
                                      }
                                    : null,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    Image.memory(
                                      frameBytes,
                                      fit: BoxFit.fill,
                                      gaplessPlayback: true,
                                    ),
                                    if (_tapIndicatorNorm != null)
                                      Positioned(
                                        left: (_tapIndicatorNorm!.dx *
                                                boxSize.width) -
                                            16,
                                        top: (_tapIndicatorNorm!.dy *
                                                boxSize.height) -
                                            16,
                                        child: IgnorePointer(
                                          child: Container(
                                            width: 32,
                                            height: 32,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: _tapIndicatorColor
                                                  .withValues(alpha: 0.28),
                                              border: Border.all(
                                                color: _tapIndicatorColor,
                                                width: 2,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),

              // Top floating HUD
              if (_hudVisible)
                Positioned(
                  top: 10,
                  left: 12,
                  right: 12,
                  child: SafeArea(
                    child: Row(
                      children: [
                        _HudPill(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              InkWell(
                                onTap: () => Navigator.of(context).pop(),
                                child: const Padding(
                                  padding: EdgeInsets.all(6),
                                  child: Icon(
                                    Icons.arrow_back_rounded,
                                    color: Colors.white,
                                    size: 18,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(
                                  color: isOnline
                                      ? const Color(0xFF22C55E)
                                      : const Color(0xFFEF4444),
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '${pc?.pcName ?? "PC"} • $modeLabel',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(width: 6),
                            ],
                          ),
                        ),
                        const Spacer(),
                        if (canJumpCinema) ...[
                          _actionChip(
                            label: '4K Cinema',
                            icon: Icons.movie_filter_rounded,
                            active: true,
                            onTap: () {
                              setState(() => _userForcedDesktop = false);
                              _syncVlcCinema();
                            },
                          ),
                          const SizedBox(width: 6),
                        ],
                        _HudPill(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: _hdQuality
                                    ? 'HD Mode (Tap for Fast)'
                                    : 'Fast Mode (Tap for HD)',
                                onPressed: _toggleQuality,
                                icon: Text(
                                  _hdQuality ? 'HD' : 'SD',
                                  style: const TextStyle(
                                    color: Color(0xFF00D2B8),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Reset Zoom',
                                onPressed: _resetZoom,
                                icon: const Icon(
                                  Icons.zoom_out_map_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: _isLandscape
                                    ? 'Switch to Portrait'
                                    : 'Switch to Landscape',
                                onPressed: _toggleOrientation,
                                icon: Icon(
                                  _isLandscape
                                      ? Icons.screen_lock_portrait_rounded
                                      : Icons.screen_lock_landscape_rounded,
                                  color: Colors.white,
                                  size: 18,
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                tooltip: 'Hide Controls',
                                onPressed: () =>
                                    setState(() => _hudVisible = false),
                                icon: const Icon(
                                  Icons.visibility_off_rounded,
                                  color: Colors.white70,
                                  size: 18,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                )
              else
                Positioned(
                  top: 10,
                  right: 12,
                  child: SafeArea(
                    child: _HudPill(
                      child: IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: 'Show Controls',
                        onPressed: () => setState(() => _hudVisible = true),
                        icon: const Icon(
                          Icons.tune_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ),

              // Bottom Control Toolbar + Live Keyboard
              if (_hudVisible)
                Positioned(
                  left: 12,
                  right: 12,
                  bottom: 10,
                  child: SafeArea(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_keyboardOpen) _buildKeyboardDrawer(),
                        _HudPill(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 4,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _modeChip(
                                  label: 'Tap',
                                  icon: Icons.touch_app_rounded,
                                  selected: _mode == _PcTouchMode.tap,
                                  onTap: () =>
                                      setState(() => _mode = _PcTouchMode.tap),
                                ),
                                _modeChip(
                                  label: 'Drag',
                                  icon: Icons.pan_tool_alt_rounded,
                                  selected: _mode == _PcTouchMode.drag,
                                  onTap: () =>
                                      setState(() => _mode = _PcTouchMode.drag),
                                ),
                                _modeChip(
                                  label: 'Scroll',
                                  icon: Icons.swap_vert_rounded,
                                  selected: _mode == _PcTouchMode.scroll,
                                  onTap: () => setState(
                                      () => _mode = _PcTouchMode.scroll),
                                ),
                                _modeChip(
                                  label: 'Zoom/Pan',
                                  icon: Icons.pinch_rounded,
                                  selected: _mode == _PcTouchMode.panZoom,
                                  onTap: () => setState(
                                      () => _mode = _PcTouchMode.panZoom),
                                ),
                                const SizedBox(width: 6),
                                _actionChip(
                                  label: 'Win',
                                  icon: Icons.window_rounded,
                                  active: false,
                                  onTap: () {
                                    HapticFeedback.selectionClick();
                                    _sendKey('win');
                                  },
                                ),
                                const SizedBox(width: 6),
                                _actionChip(
                                  label: 'Keyboard',
                                  icon: Icons.keyboard_rounded,
                                  active: _keyboardOpen,
                                  onTap: _toggleKeyboard,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              if (showVlcRestartNotice)
                Positioned(
                  top: _hudVisible ? 58 : 14,
                  left: 14,
                  right: 60,
                  child: SafeArea(
                    child: Align(
                      alignment: Alignment.topLeft,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131B2E).withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: const Color(0xFF00D2B8).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.movie_filter_rounded,
                              size: 15,
                              color: Color(0xFF00D2B8),
                            ),
                            const SizedBox(width: 8),
                            const Flexible(
                              child: Text(
                                'Restart VLC once on PC to enable 4K Direct Cinema Stream',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              onTap: () => setState(() => _dismissedNotice = true),
                              child: const Icon(
                                Icons.close_rounded,
                                size: 15,
                                color: Colors.white60,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCinemaScaffold(BuildContext context) {
    final c = widget.connection;
    final durSec = _playerDur.inSeconds > 0
        ? _playerDur.inSeconds.toDouble()
        : (c.vlcCinemaDurationSec > 0 ? c.vlcCinemaDurationSec : 1.0);
    final posSec = (_isScrubbing ? _scrubSeconds : _playerPos.inSeconds.toDouble())
        .clamp(0.0, durSec);
    final sizeTag = _formatBytes(c.vlcCinemaFileSize);

    return Scaffold(
      backgroundColor: const Color(0xFF0B101B),
      body: Stack(
        children: [
          Positioned.fill(
            child: Center(
              child: Video(
                controller: _vlcController!,
                controls: NoVideoControls,
                subtitleViewConfiguration: const SubtitleViewConfiguration(
                  style: TextStyle(
                    height: 1.35,
                    fontSize: 22,
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    backgroundColor: Color(0x88000000),
                  ),
                  padding: EdgeInsets.fromLTRB(20, 0, 20, 28),
                ),
              ),
            ),
          ),
          // Double-tap left/right -10s/+10s quick seek zones (disabled while Touch Locked)
          if (!_cinemaTouchLocked)
            Positioned.fill(
              child: Row(
                children: [
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => setState(() => _hudVisible = !_hudVisible),
                      onDoubleTap: () => _seekCinemaBy(-10),
                    ),
                  ),
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () => setState(() => _hudVisible = !_hudVisible),
                      onDoubleTap: () => _seekCinemaBy(10),
                    ),
                  ),
                ],
              ),
            )
          else
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => setState(() => _hudVisible = !_hudVisible),
              ),
            ),
          if (_playerBuffering)
            const Center(
              child: CircularProgressIndicator(color: Color(0xFF00D2B8)),
            ),
          if (_hudVisible && !_cinemaTouchLocked)
            Positioned(
              top: 10,
              left: 12,
              right: 12,
              child: SafeArea(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 260),
                        child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: const Color(0xFF131B2E).withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: const Color(0xFF00D2B8).withValues(alpha: 0.4),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            InkWell(
                              onTap: () => Navigator.of(context).pop(),
                              child: const Icon(
                                Icons.arrow_back_rounded,
                                color: Colors.white,
                                size: 18,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Container(
                              width: 7,
                              height: 7,
                              decoration: const BoxDecoration(
                                color: Color(0xFF00D2B8),
                                shape: BoxShape.circle,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                '${c.vlcCinemaTitle.isNotEmpty ? c.vlcCinemaTitle : "VLC 4K Cinema"}${sizeTag.isNotEmpty ? " • $sizeTag" : ""}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF00D2B8).withValues(alpha: 0.16),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                c.connectionMode == 'global'
                                    ? '4K Direct • Cloud'
                                    : '4K Direct • LAN',
                                style: const TextStyle(
                                  color: Color(0xFF00D2B8),
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    _actionChip(
                      label: 'Desktop',
                      icon: Icons.desktop_windows_rounded,
                      active: false,
                      onTap: () {
                        setState(() => _userForcedDesktop = true);
                        _syncVlcCinema();
                      },
                    ),
                    const SizedBox(width: 6),
                    _actionChip(
                      label: _unlockBusy
                          ? 'Unlocking...'
                          : (c.pcLocked ? 'Unlock Screen' : 'Lock Screen'),
                      icon: c.pcLocked
                          ? Icons.lock_open_rounded
                          : Icons.lock_outline_rounded,
                      active: c.pcLocked,
                      activeColor: const Color(0xFF00D2B8),
                      onTap: () async {
                        if (_unlockBusy) return;
                        HapticFeedback.mediumImpact();
                        if (c.pcLocked) {
                          setState(() => _unlockBusy = true);
                          try {
                            final (ok, msg) =
                                await c.unlockPcWithBiometrics();
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text(msg),
                                  backgroundColor: ok
                                      ? const Color(0xFF00A896)
                                      : const Color(0xFFB91C1C),
                                  duration: const Duration(seconds: 2),
                                ),
                              );
                            }
                          } finally {
                            if (mounted) setState(() => _unlockBusy = false);
                          }
                        } else {
                          await c.lockPcScreenOff();
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Laptop locked & screen turned off (stream active)',
                                ),
                                duration: Duration(seconds: 2),
                              ),
                            );
                          }
                        }
                      },
                    ),
                    const SizedBox(width: 6),
                    _actionChip(
                      label: 'Touch Lock',
                      icon: Icons.touch_app_rounded,
                      active: false,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        setState(() => _cinemaTouchLocked = true);
                      },
                    ),
                    const SizedBox(width: 6),
                    _HudPill(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: _toggleOrientation,
                            icon: Icon(
                              _isLandscape
                                  ? Icons.screen_lock_portrait_rounded
                                  : Icons.screen_lock_landscape_rounded,
                              color: Colors.white,
                              size: 18,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            onPressed: () => setState(() => _hudVisible = false),
                            icon: const Icon(
                              Icons.visibility_off_rounded,
                              color: Colors.white70,
                              size: 18,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            )
          else if (_cinemaTouchLocked && _hudVisible)
            Positioned(
              top: 10,
              right: 12,
              child: SafeArea(
                child: _actionChip(
                  label: 'Unlock Touch',
                  icon: Icons.lock_open_rounded,
                  active: true,
                  activeColor: const Color(0xFF00D2B8),
                  onTap: () {
                    HapticFeedback.selectionClick();
                    setState(() => _cinemaTouchLocked = false);
                  },
                ),
              ),
            )
          else
            Positioned(
              top: 10,
              right: 12,
              child: SafeArea(
                child: _HudPill(
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    onPressed: () => setState(() => _hudVisible = true),
                    icon: Icon(
                      _cinemaTouchLocked ? Icons.lock_open_rounded : Icons.tune_rounded,
                      color: _cinemaTouchLocked ? const Color(0xFF00D2B8) : Colors.white,
                      size: 18,
                    ),
                  ),
                ),
              ),
            ),
          if (_hudVisible && !_cinemaTouchLocked)
            Positioned(
              left: 14,
              right: 14,
              bottom: 12,
              child: SafeArea(
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                  decoration: BoxDecoration(
                    color: const Color(0xFF131B2E).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.14),
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            _formatDuration(Duration(seconds: posSec.round())),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: const Color(0xFF00D2B8),
                                inactiveTrackColor: Colors.white24,
                                thumbColor: const Color(0xFF00D2B8),
                                trackHeight: 3,
                                thumbShape: const RoundSliderThumbShape(
                                  enabledThumbRadius: 6,
                                ),
                              ),
                              child: Slider(
                                value: posSec,
                                min: 0.0,
                                max: durSec,
                                onChangeStart: (v) {
                                  setState(() {
                                    _isScrubbing = true;
                                    _scrubSeconds = v;
                                  });
                                },
                                onChanged: (v) {
                                  setState(() => _scrubSeconds = v);
                                },
                                onChangeEnd: (v) {
                                  setState(() => _isScrubbing = false);
                                  final target = v.round();
                                  _vlcPlayer?.seek(Duration(seconds: target));
                                  widget.connection.sendVlcCinemaCommand(
                                    'seek',
                                    val: target,
                                  );
                                },
                              ),
                            ),
                          ),
                          Text(
                            _formatDuration(Duration(seconds: durSec.round())),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          IconButton(
                            tooltip: 'Rewind 10s',
                            onPressed: () => _seekCinemaBy(-10),
                            icon: const Icon(
                              Icons.replay_10_rounded,
                              color: Colors.white,
                            ),
                          ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF00D2B8),
                              foregroundColor: const Color(0xFF0B101B),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 8,
                              ),
                            ),
                            onPressed: _toggleCinemaPlayPause,
                            icon: Icon(
                              _playerPlaying
                                  ? Icons.pause_rounded
                                  : Icons.play_arrow_rounded,
                            ),
                            label: Text(
                              _playerPlaying ? 'Pause' : 'Play',
                              style: const TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Forward 10s',
                            onPressed: () => _seekCinemaBy(10),
                            icon: const Icon(
                              Icons.forward_10_rounded,
                              color: Colors.white,
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: Colors.white,
                              side: BorderSide(
                                color: Colors.white.withValues(alpha: 0.2),
                              ),
                            ),
                            onPressed: _openAudioSubtitleSheet,
                            icon: const Icon(Icons.subtitles_rounded, size: 17),
                            label: const Text(
                              'Audio / CC',
                              style: TextStyle(fontSize: 11.5),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Stop VLC',
                            onPressed: () {
                              widget.connection.sendVlcCinemaCommand('stop');
                            },
                            icon: const Icon(
                              Icons.stop_circle_outlined,
                              color: Color(0xFFEF4444),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildKeyboardDrawer() {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0E1525).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _keyController,
                  focusNode: _keyFocusNode,
                  autocorrect: false,
                  enableSuggestions: false,
                  style: const TextStyle(color: Colors.white, fontSize: 13.5),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Type here to type live on laptop...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    filled: true,
                    fillColor: const Color(0xFF080C14),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                  ),
                  onChanged: _onKeyboardChanged,
                  onSubmitted: (_) {
                    _enqueueInput(
                      () => widget.connection.sendPcScreenInput({
                        'cmd': 'key',
                        'key': 'enter',
                      }),
                    );
                    _lastSyncedText = '';
                    _resetInputController();
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                onPressed: _toggleKeyboard,
                icon: const Icon(Icons.close_rounded, color: Colors.white70),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _keyBtn('Esc', () => _sendKey('esc')),
                _keyBtn('Tab', () => _sendKey('tab')),
                _keyBtn('Enter', () => _sendKey('enter')),
                _keyBtn('Backspace', () => _sendKey('backspace')),
                _keyBtn('Win', () => _sendKey('win')),
                _keyBtn('Alt+Tab', () => _sendShortcut(const ['alt', 'tab'])),
                _keyBtn('Ctrl+C', () => _sendShortcut(const ['ctrl', 'c'])),
                _keyBtn('Ctrl+V', () => _sendShortcut(const ['ctrl', 'v'])),
                _keyBtn('←', () => _sendKey('left')),
                _keyBtn('↑', () => _sendKey('up')),
                _keyBtn('↓', () => _sendKey('down')),
                _keyBtn('→', () => _sendKey('right')),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _sendKey(String key) {
    widget.connection.sendPcScreenInput({'cmd': 'key', 'key': key});
  }

  void _sendShortcut(List<String> keys) {
    widget.connection.sendPcScreenInput({'cmd': 'shortcut', 'keys': keys});
  }

  Widget _keyBtn(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.white,
          side: BorderSide(color: Colors.white.withValues(alpha: 0.18)),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: onTap,
        child: Text(label, style: const TextStyle(fontSize: 11)),
      ),
    );
  }

  Widget _modeChip({
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? const Color(0xFF00D2B8).withValues(alpha: 0.22)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selected
                  ? const Color(0xFF00D2B8)
                  : Colors.white.withValues(alpha: 0.14),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? const Color(0xFF00D2B8) : Colors.white70,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: selected ? const Color(0xFF00D2B8) : Colors.white70,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionChip({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback onTap,
    Color activeColor = const Color(0xFF38BDF8),
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(20),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.24)
              : Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active
                ? activeColor
                : Colors.white.withValues(alpha: 0.16),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 14,
              color: active ? activeColor : Colors.white,
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: active ? activeColor : Colors.white,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HudPill extends StatelessWidget {
  final Widget child;

  const _HudPill({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: child,
    );
  }
}
