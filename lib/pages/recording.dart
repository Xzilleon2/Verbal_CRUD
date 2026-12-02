import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:verbal_crud/controller/queue_controller.dart';

class RecordPage extends StatefulWidget {
  const RecordPage({super.key});

  /// Route opened after creating a recording.
  static const String nextRoute = '/queue';

  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

class _RecordPageState extends State<RecordPage> {
  static const int _barCount = 38;
  static const Duration _tick = Duration(milliseconds: 100);
  static const int _bitRate = 64000;
  static const int _sampleRate = 16000;

  final AudioRecorder _recorder = AudioRecorder();
  final TextEditingController _title =
      TextEditingController(text: 'Initial Recording');
  // growable: true is required because _onTick calls removeAt(0).
  final List<double> _levels =
      List<double>.filled(_barCount, 0.05, growable: true);

  StreamSubscription<Amplitude>? _ampSub;
  Timer? _timer;
  String? _path;

  double _micLevel = 0.05; // latest microphone level 0..1
  Duration _elapsed = Duration.zero;
  bool _ready = false; // recorder actually started
  bool _recording = true; // false while paused
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(_tick, _onTick);
    _startRecording();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _ampSub?.cancel();
    _recorder.dispose();
    _title.dispose();
    super.dispose();
  }

  // ---------- recording ----------

  Future<void> _startRecording() async {
    try {
      if (!await _recorder.hasPermission()) {
        _fail('Microphone access is off. Turn it on for Verbal in your '
            'phone Settings, then open this screen again.');
        return;
      }

      final Directory dir = await getTemporaryDirectory();
      _path = '${dir.path}/verbal_${DateTime.now().millisecondsSinceEpoch}.m4a';

      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: _bitRate,
          sampleRate: _sampleRate,
          numChannels: 1,
        ),
        path: _path!,
      );

      // current is in dB: about -60 (quiet) to 0 (loud).
      _ampSub = _recorder
          .onAmplitudeChanged(_tick)
          .listen((a) => _micLevel = ((a.current + 60) / 60).clamp(0.05, 1.0));

      if (mounted) setState(() => _ready = true);
    } catch (_) {
      _fail('Could not start recording. Please try again.');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _recording = false;
      _saving = false;
      _error = message;
    });
  }

  void _onTick(Timer t) {
    if (!mounted) return;
    final bool live = _ready && _recording;
    setState(() {
      _levels.removeAt(0);
      _levels.add(live ? _micLevel : 0.03);
      if (live) _elapsed += _tick;
    });
  }

  // ---------- actions ----------

  Future<void> _togglePause() async {
    if (!_ready || _saving) return;
    final bool resume = !_recording;
    setState(() => _recording = resume);
    if (resume) {
      await _recorder.resume();
    } else {
      await _recorder.pause();
    }
  }

  /// Throws away the current audio and starts a new recording from 00:00.
  Future<void> _restart() async {
    if (_saving || !_ready) return;

    // Short takes are restarted straight away; longer ones ask first.
    if (_elapsed.inSeconds >= 2) {
      final bool wasRecording = _recording;
      if (wasRecording) await _togglePause();
      if (!mounted) return;

      final bool? ok = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: _C.card,
          title: const Text('Restart recording?',
              style: TextStyle(color: _C.text)),
          content: const Text('The audio so far will be discarded.',
              style: TextStyle(color: _C.textSecondary)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Keep recording',
                  style: TextStyle(color: _C.text)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Restart', style: TextStyle(color: _C.error)),
            ),
          ],
        ),
      );
      if (!mounted) return;

      if (ok != true) {
        if (wasRecording) await _togglePause();
        return;
      }
    }

    await _ampSub?.cancel();
    _ampSub = null;
    await _discard();
    if (!mounted) return;

    setState(() {
      _elapsed = Duration.zero;
      _micLevel = 0.05;
      _levels.fillRange(0, _levels.length, 0.05);
      _ready = false;
      _recording = true;
      _error = null;
    });
    await _startRecording();
  }

  /// Stops recording, moves the file out of the temp folder and opens the
  /// queue screen with the recording's details.
  Future<void> _stopAndQueue() async {
    if (_saving || !_ready) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _recording = false;
      _saving = true;
    });

    final String? finalPath = await _recorder.stop();
    await _ampSub?.cancel();

    final File? file = finalPath == null ? null : File(finalPath);
    if (file == null || !await file.exists() || await file.length() == 0) {
      _fail('The recording could not be saved. Please try again.');
      return;
    }

    final String title =
        _title.text.trim().isEmpty ? 'Untitled' : _title.text.trim();

    try {
      // Copies the audio into the app folder, deletes the temp file, saves
      // the item and starts transcribing as soon as nothing else is running.
      await TranscriptQueueController.instance
          .add(path: file.path, title: title, deleteSource: true);
    } catch (_) {
      _fail('The recording could not be saved. Please try again.');
      return;
    }

    if (!mounted) return;
    if (Navigator.canPop(context)) {
      Navigator.pop(context); // the queue page is already underneath
    } else {
      Navigator.pushReplacementNamed(context, RecordPage.nextRoute);
    }
  }

  Future<void> _discard() async {
    try {
      await _recorder.stop();
    } catch (_) {}
    final String? p = _path;
    if (p == null) return;
    try {
      final f = File(p);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _close() async {
    if (_saving) return;
    if (_elapsed.inSeconds < 2) {
      await _discard();
      if (mounted) Navigator.pop(context);
      return;
    }

    final bool wasRecording = _recording;
    if (wasRecording) await _togglePause();
    if (!mounted) return;

    final bool? discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: _C.card,
        title: const Text('Discard this recording?',
            style: TextStyle(color: _C.text)),
        content: const Text("The audio won't be saved.",
            style: TextStyle(color: _C.textSecondary)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep recording',
                style: TextStyle(color: _C.text)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard', style: TextStyle(color: _C.error)),
          ),
        ],
      ),
    );
    if (!mounted) return;

    if (discard == true) {
      await _discard();
      if (mounted) Navigator.pop(context);
    } else if (wasRecording) {
      await _togglePause();
    }
  }

  // ---------- helpers ----------

  String _format(Duration d) {
    final String m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final String s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:$m:$s' : '$m:$s';
  }

  String get _status {
    if (_error != null) return 'Unavailable';
    if (_saving) return 'Queuing';
    if (!_ready) return 'Starting';
    return _recording ? 'Recording' : 'Paused';
  }

  /// Estimated file size so far, in MB (bytes per second = bitRate / 8).
  String get _sizeMb =>
      (_elapsed.inMilliseconds * _bitRate / 8000 / 1048576).toStringAsFixed(1);

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _C.bg,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            Expanded(
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _titleField(),
                    const SizedBox(height: 32),
                    _timerBlock(),
                    const SizedBox(height: 24),
                    _waveform(),
                    const SizedBox(height: 24),
                    if (_error != null)
                      Text(_error!,
                          style: const TextStyle(color: _C.error, height: 1.4)),
                  ],
                ),
              ),
            ),
            _controls(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 20, 0),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Close recording',
            icon: const Icon(Icons.close, color: _C.text),
            onPressed: _close,
          ),
          const Spacer(),
          Icon(
            Icons.circle,
            size: 10,
            color: _recording ? _C.error : _C.textSecondary,
          ),
          const SizedBox(width: 8),
          Text(_status,
              style: const TextStyle(fontSize: 13, color: _C.textSecondary)),
        ],
      ),
    );
  }

  Widget _titleField() {
    return TextField(
      controller: _title,
      cursorColor: _C.accent,
      style: const TextStyle(
        fontFamily: 'Newsreader',
        fontFamilyFallback: ['Georgia', 'serif'],
        fontSize: 26,
        color: _C.text,
      ),
      decoration: const InputDecoration(
        labelText: 'Recording title',
        labelStyle: TextStyle(color: _C.textSecondary),
        enabledBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: _C.divider),
        ),
        focusedBorder: UnderlineInputBorder(
          borderSide: BorderSide(color: _C.accent),
        ),
      ),
    );
  }

  Widget _timerBlock() {
    return Center(
      child: Column(
        children: [
          Text(
            _format(_elapsed),
            style: TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: const ['Georgia', 'serif'],
              fontSize: 60,
              height: 1,
              color: _recording ? _C.text : _C.textSecondary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '$_sizeMb MB · saved on this device',
            style: const TextStyle(fontSize: 12, color: _C.textSecondary),
          ),
        ],
      ),
    );
  }

  /// Simple bar waveform: newest level on the right.
  Widget _waveform() {
    return SizedBox(
      height: 120,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final double level in _levels)
            Container(
              width: 4,
              height: (level * 120).clamp(6.0, 120.0),
              decoration: BoxDecoration(
                color: _recording ? _C.accent : _C.divider,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }

  Widget _controls() {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: _C.divider)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Restart and Stop are the same size, so Pause stays centered.
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton.outlined(
                tooltip: 'Restart recording',
                iconSize: 26,
                icon: const Icon(Icons.restart_alt, color: _C.text),
                onPressed: _restart,
              ),
              const SizedBox(width: 24),
              IconButton.filled(
                tooltip: _recording ? 'Pause recording' : 'Resume recording',
                iconSize: 36,
                style: IconButton.styleFrom(
                  backgroundColor: _C.text,
                  foregroundColor: _C.bg,
                ),
                icon: Icon(_recording ? Icons.pause : Icons.play_arrow),
                onPressed: _togglePause,
              ),
              const SizedBox(width: 24),
              IconButton.outlined(
                tooltip: 'Stop and queue',
                iconSize: 26,
                icon: const Icon(Icons.stop_rounded, color: _C.error),
                onPressed: _stopAndQueue,
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: _C.text,
                foregroundColor: _C.bg,
              ),
              onPressed: _saving ? null : _stopAndQueue,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: _C.bg),
                    )
                  : const Icon(Icons.queue),
              label: Text(_saving ? 'Queuing…' : 'Queue recording'),
            ),
          ),
        ],
      ),
    );
  }
}