import 'package:flutter/material.dart';

import 'package:verbal_crud/controller/queue_controller.dart';
import 'package:verbal_crud/services/transcription_service.dart';

/// Minimal transcript page: view and edit the transcribed text in one place.
///
/// Route arguments: {'jobId': String, 'title': String}
///
/// CRUD
///   Create : "Add segment" button
///   Read   : loads the saved transcript for the job
///   Update : edit any segment's text, then Save
///   Delete : trash icon on a segment (an emptied segment is removed on Save)
///
/// Nothing is written until Save. Leaving with unsaved changes asks first.
/// Changed segments get their word timings re-spread evenly over the
/// segment's time range; untouched segments keep their original timings.
class TranscriptPage extends StatefulWidget {
  const TranscriptPage({super.key});

  static const String route = '/transcript';

  @override
  State<TranscriptPage> createState() => _TranscriptPageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

/// One editable segment.
class _Seg {
  final double start;
  final double end;
  final String? speaker;
  final List<TWord> words;
  final String original;
  final TextEditingController controller;

  _Seg(this.start, this.end, String text,
      {this.speaker, this.words = const []})
      : original = text,
        controller = TextEditingController(text: text);

  bool get changed => controller.text.trim() != original.trim();
}

class _TranscriptPageState extends State<TranscriptPage> {
  final TranscriptQueueController _queue = TranscriptQueueController.instance;
  final List<_Seg> _segs = [];

  Transcript? _source;
  String _jobId = '';
  String _title = '';
  bool _loaded = false;
  bool _loading = true;
  bool _saving = false;
  bool _structureChanged = false; // a segment was added or deleted
  String? _error;

  bool get _dirty => _structureChanged || _segs.any((s) => s.changed);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    _load(ModalRoute.of(context)?.settings.arguments);
  }

  @override
  void dispose() {
    for (final s in _segs) {
      s.controller.dispose();
    }
    super.dispose();
  }

  // ---------- READ ----------

  Future<void> _load(Object? args) async {
    if (args is Map) {
      _jobId = args['jobId']?.toString() ?? '';
      _title = '${args['title'] ?? ''}';
    }

    Transcript? t;
    if (_jobId.isNotEmpty) {
      await _queue.ensureLoaded();
      final job = _queue.byId(_jobId);
      if (job != null && _title.isEmpty) _title = job.title;
      // Only finished transcriptions are shown here.
      if (job != null && job.status == TranscriptStatus.done) {
        t = await _queue.loadTranscript(_jobId);
      }
    }
    if (!mounted) return;

    if (t == null) {
      setState(() {
        _loading = false;
        _error = 'This transcript could not be found on this device.';
      });
      return;
    }
    setState(() {
      _setSegments(t!);
      _loading = false;
    });
  }

  /// Replaces the editable list with the segments of [t].
  void _setSegments(Transcript t) {
    for (final s in _segs) {
      s.controller.dispose();
    }
    _segs
      ..clear()
      ..addAll(t.segments.map(
        (s) => _Seg(s.start, s.end, s.text, speaker: s.speaker, words: s.words),
      ));
    _source = t;
    _structureChanged = false;
  }

  // ---------- CREATE ----------

  void _addSegment() {
    setState(() {
      final double at = _segs.isEmpty ? 0 : _segs.last.end;
      _segs.add(_Seg(at, at, ''));
      _structureChanged = true;
    });
  }

  // ---------- DELETE ----------

  void _deleteSegment(int i) {
    final _Seg s = _segs[i];
    setState(() {
      _segs.removeAt(i);
      _structureChanged = true;
    });
    // Dispose after the field has left the tree.
    WidgetsBinding.instance.addPostFrameCallback((_) => s.controller.dispose());
  }

  // ---------- UPDATE (save) ----------

  List<TWord> _spreadWords(double start, double end, String text) {
    final parts =
        text.split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
    final double span = (end - start) / (parts.isEmpty ? 1 : parts.length);
    return [
      for (int k = 0; k < parts.length; k++)
        TWord(parts[k], start + k * span, start + (k + 1) * span),
    ];
  }

  Future<void> _save() async {
    if (_saving || _source == null) return;
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);

    try {
      final out = <TSegment>[];
      for (final s in _segs) {
        final String text = s.controller.text.trim();
        if (text.isEmpty) continue; // empty segments are dropped
        out.add(TSegment(
          s.start,
          s.end,
          text,
          s.changed ? _spreadWords(s.start, s.end, text) : s.words,
          speaker: s.speaker,
        ));
      }
      final src = _source!;
      final t = Transcript(
          out.map((e) => e.text).join(' '), src.language, src.duration, out);

      await _queue.saveTranscript(_jobId, t);
      if (!mounted) return;
      setState(() {
        _setSegments(t); // the saved text becomes the new baseline
        _saving = false;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Transcript saved')));
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Could not save')));
    }
  }

  // ---------- leaving ----------

  Future<void> _confirmLeave() async {
    final bool? discard = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: _C.card,
        title: const Text('Discard changes?',
            style: TextStyle(color: _C.text)),
        content: const Text('Your edits have not been saved.',
            style: TextStyle(color: _C.muted)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep editing', style: TextStyle(color: _C.text)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Discard', style: TextStyle(color: _C.error)),
          ),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  // ---------- helpers ----------

  String _fmt(double s) {
    final int t = s.floor();
    final int h = t ~/ 3600;
    final String m = ((t % 3600) ~/ 60).toString().padLeft(2, '0');
    final String sec = (t % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$sec' : '$m:$sec';
  }

  // ---------- build ----------

  @override
  Widget build(BuildContext context) {
    final bool dirty = _dirty;

    return PopScope(
      canPop: !dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        backgroundColor: _C.bg,
        appBar: AppBar(
          backgroundColor: _C.bg,
          foregroundColor: _C.text,
          elevation: 0,
          title: Text(_title.isEmpty ? 'Transcript' : _title,
              maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            if (_error == null && !_loading)
              TextButton(
                onPressed: dirty && !_saving ? _save : null,
                child: Text(
                  _saving ? 'Saving…' : 'Save',
                  style: TextStyle(color: dirty ? _C.accent : _C.muted),
                ),
              ),
          ],
        ),
        floatingActionButton: (_error == null && !_loading)
            ? FloatingActionButton.extended(
                onPressed: _addSegment,
                backgroundColor: _C.accent,
                foregroundColor: _C.bg,
                icon: const Icon(Icons.add),
                label: const Text('Add segment'),
              )
            : null,
        body: _body(),
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: _C.accent),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Text(_error!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: _C.muted)),
        ),
      );
    }
    if (_segs.isEmpty) {
      return const Center(
        child: Text('No text yet. Add a segment to start.',
            style: TextStyle(color: _C.muted)),
      );
    }

    return ListView.builder(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      itemCount: _segs.length,
      itemBuilder: (context, i) {
        final _Seg s = _segs[i];
        return Container(
          key: ObjectKey(s),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.fromLTRB(14, 4, 4, 12),
          decoration: BoxDecoration(
            color: _C.card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _C.divider),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(_fmt(s.start),
                      style: const TextStyle(fontSize: 12, color: _C.muted)),
                  if (s.changed) ...[
                    const SizedBox(width: 8),
                    const Text('Edited',
                        style: TextStyle(fontSize: 12, color: _C.accent)),
                  ],
                  const Spacer(),
                  IconButton(
                    tooltip: 'Delete segment',
                    icon: const Icon(Icons.delete_outline,
                        size: 20, color: _C.muted),
                    onPressed: () => _deleteSegment(i),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: TextField(
                  controller: s.controller,
                  onChanged: (_) => setState(() {}),
                  maxLines: null,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  cursorColor: _C.accent,
                  style: const TextStyle(
                      fontSize: 15, height: 1.6, color: _C.text),
                  decoration: const InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: 'Empty segments are removed when saved',
                    hintStyle: TextStyle(color: _C.muted),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}