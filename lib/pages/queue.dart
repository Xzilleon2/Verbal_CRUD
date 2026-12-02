import 'package:flutter/material.dart';
import 'package:verbal_crud/controller/queue_controller.dart';

class QueuePage extends StatefulWidget {
  const QueuePage({super.key});

  static const String recordRoute = '/record';
  static const String transcriptRoute = '/transcript';

  @override
  State<QueuePage> createState() => _QueuePageState();
}

class _C {
  static const Color bg = Color(0xFF171916);
  static const Color secondaryBg = Color(0xFF22251F);
  static const Color card = Color(0xFF292C25);
  static const Color accent = Color(0xFFA7B77A);
  static const Color text = Color(0xFFF1EFE5);
  static const Color textSecondary = Color(0xFFA6A79D);
  static const Color muted = Color(0xFF92968A);
  static const Color divider = Color(0xFF383B33);
  static const Color error = Color(0xFFE0907A);
}

class _QueuePageState extends State<QueuePage> {
  final TranscriptQueueController _queue = TranscriptQueueController.instance;

  @override
  void initState() {
    super.initState();
    _queue.ensureLoaded(); // loads saved items and starts the worker
  }

  // ---------- actions (all go through the controller) ----------

  Future<void> _confirm({
    required String title,
    required String message,
    required String confirm,
    required String keep,
    required QueueTranscript item,
  }) async {
    final bool? ok = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (_) => _ConfirmSheet(
        title: title,
        message: message,
        confirm: confirm,
        keep: keep,
      ),
    );
    if (ok == true && mounted) _queue.remove(item);
  }

  void _confirmDelete(QueueTranscript t) => _confirm(
        title: 'Delete this transcript?',
        message: '"${t.title}" and its audio will be permanently deleted '
            'from this device.',
        confirm: 'Delete',
        keep: 'Keep it',
        item: t,
      );

  void _confirmCancel(QueueTranscript t) {
    // A waiting file has no progress to lose, so no need to ask.
    if (t.status == TranscriptStatus.waiting) {
      _queue.remove(t);
      return;
    }
    _confirm(
      title: 'Cancel this file?',
      message: 'Progress so far will be lost and the file is removed from '
          'the queue.',
      confirm: 'Cancel and remove',
      keep: 'Keep going',
      item: t,
    );
  }

  // ---------- helpers ----------

  String _mb(num bytes) => (bytes / 1048576).toStringAsFixed(1);

  String _duration(double? sec) {
    if (sec == null || sec <= 0) return '';
    final int t = sec.round();
    final int h = t ~/ 3600;
    final int m = (t % 3600) ~/ 60;
    final int s = t % 60;
    if (h > 0) return '$h h ${m.toString().padLeft(2, '0')} min';
    if (m > 0) return '$m min';
    return '$s s';
  }

  String _ago(DateTime t) {
    final Duration d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  String _language(String? l) {
    if (l == null || l.isEmpty) return '';
    return l[0].toUpperCase() + l.substring(1);
  }

  String _detail(QueueTranscript t) {
    switch (t.status) {
      case TranscriptStatus.uploading:
        return 'Uploading · ${_mb(t.sizeBytes * t.progress)} of ${_mb(t.sizeBytes)} MB';
      case TranscriptStatus.transcribing:
        return 'Transcribing speech';
      case TranscriptStatus.waiting:
        return 'Waiting · ${_mb(t.sizeBytes)} MB';
      case TranscriptStatus.done:
        return [
          _duration(t.durationSec),
          _language(t.language),
          'finished ${_ago(t.finishedAt ?? t.createdAt)}',
        ].where((s) => s.isNotEmpty).join(' · ');
      case TranscriptStatus.failed:
        return t.error ?? 'Something went wrong.';
    }
  }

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
              // Rebuilds whenever the controller changes (progress, status...).
              child: ListenableBuilder(
                listenable: _queue,
                builder: (context, _) => ListView(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(0, 6, 0, 14),
                      child: Text(
                        'Queue',
                        style: TextStyle(
                          fontFamily: 'Newsreader',
                          fontFamilyFallback: ['Georgia', 'serif'],
                          fontSize: 34,
                          height: 1.1,
                          letterSpacing: -0.3,
                          color: _C.text,
                        ),
                      ),
                    ),
                    ..._content(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _circleButton(
            icon: Icons.arrow_back_ios_new,
            label: 'Back',
            onTap: () {
              if (Navigator.canPop(context)) {
                Navigator.pop(context);
              } else {
                Navigator.pushReplacementNamed(context, QueuePage.recordRoute);
              }
            },
          ),
          _circleButton(
            icon: Icons.add,
            label: 'New recording',
            onTap: () => Navigator.pushNamed(context, QueuePage.recordRoute),
          ),
        ],
      ),
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    double size = 44,
    double iconSize = 18,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: _C.card,
            shape: BoxShape.circle,
            border: Border.all(color: _C.divider),
          ),
          child: Icon(icon, size: iconSize, color: _C.text),
        ),
      ),
    );
  }

  List<Widget> _content() {
    if (!_queue.loaded) return const [];

    final active = _queue.active;
    final completed = _queue.completed;
    final failed = _queue.failed;
    final List<Widget> out = [];

    if (active.isNotEmpty) {
      out.add(_sectionTitle('In progress'));
      out.addAll(active.map(_activeRow));
    }
    if (completed.isNotEmpty) {
      out.add(_sectionTitle('Completed'));
      out.addAll(completed.map(_completedRow));
    }
    if (failed.isNotEmpty) {
      out.add(_sectionTitle('Needs attention'));
      out.addAll(failed.map((t) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _failedCard(t),
          )));
    }

    if (out.isEmpty) {
      out.add(const Padding(
        padding: EdgeInsets.only(top: 56),
        child: Center(
          child: Column(
            children: [
              Icon(Icons.inbox_outlined, size: 36, color: _C.muted),
              SizedBox(height: 10),
              Text(
                'Your queue is empty.\nTap + to record a file.',
                textAlign: TextAlign.center,
                style: TextStyle(color: _C.textSecondary, height: 1.4),
              ),
            ],
          ),
        ),
      ));
    }
    return out;
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 6),
      child: Text(
        title,
        style: const TextStyle(
          fontFamily: 'Newsreader',
          fontFamilyFallback: ['Georgia', 'serif'],
          fontSize: 21,
          color: _C.text,
        ),
      ),
    );
  }

  Widget _iconBox(QueueTranscript t) {
    final Widget icon;
    switch (t.status) {
      case TranscriptStatus.transcribing:
      case TranscriptStatus.uploading:
        icon = const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: _C.accent,
            backgroundColor: _C.divider,
          ),
        );
        break;
      case TranscriptStatus.waiting:
        icon = const Icon(Icons.schedule, size: 20, color: _C.muted);
        break;
      case TranscriptStatus.done:
        icon = const Icon(Icons.check, size: 20, color: _C.accent);
        break;
      case TranscriptStatus.failed:
        icon = const Icon(Icons.error_outline, size: 20, color: _C.error);
        break;
    }
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: _C.secondaryBg,
        borderRadius: BorderRadius.circular(14),
      ),
      alignment: Alignment.center,
      child: icon,
    );
  }

  Widget _titleAndDetail(QueueTranscript t) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(t.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontWeight: FontWeight.w500, color: _C.text)),
        const SizedBox(height: 2),
        Text(_detail(t),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, color: _C.muted)),
      ],
    );
  }

  Widget _activeRow(QueueTranscript t) {
    final bool uploading = t.status == TranscriptStatus.uploading;
    final bool transcribing = t.status == TranscriptStatus.transcribing;

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: _C.divider)),
      ),
      child: Row(
        children: [
          _iconBox(t),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _titleAndDetail(t),
                if (uploading || transcribing)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                        // Indeterminate while transcribing (no percentage).
                        value: uploading ? t.progress : null,
                        minHeight: 6,
                        color: _C.accent,
                        backgroundColor: _C.divider,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _circleButton(
            icon: Icons.close,
            label: 'Cancel',
            size: 40,
            iconSize: 16,
            onTap: () => _confirmCancel(t),
          ),
        ],
      ),
    );
  }

  Widget _completedRow(QueueTranscript t) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => Navigator.pushNamed(
        context,
        QueuePage.transcriptRoute,
        arguments: {'title': t.title, 'jobId': t.id},
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 14),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: _C.divider)),
        ),
        child: Row(
          children: [
            _iconBox(t),
            const SizedBox(width: 12),
            Expanded(child: _titleAndDetail(t)),
            const SizedBox(width: 8),
            _circleButton(
              icon: Icons.delete_outline,
              label: 'Delete transcript',
              size: 40,
              onTap: () => _confirmDelete(t),
            ),
          ],
        ),
      ),
    );
  }

  Widget _failedCard(QueueTranscript t) {
    final bool canRetry = !(t.error ?? '').contains('no longer on this device');

    Widget button(String label, Color color, VoidCallback onTap) {
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: color == _C.error ? color : _C.divider),
            ),
            child: Text(label, style: TextStyle(fontSize: 13, color: color)),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _C.error),
      ),
      child: Column(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(Icons.warning_amber_rounded,
                    size: 20, color: _C.error),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.title,
                        style: const TextStyle(
                            fontWeight: FontWeight.w500, color: _C.text)),
                    const SizedBox(height: 2),
                    Text(_detail(t),
                        style:
                            const TextStyle(fontSize: 12, color: _C.error)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (canRetry) ...[
                button('Retry', _C.error, () => _queue.retry(t)),
                const SizedBox(width: 8),
              ],
              button('Remove', _C.textSecondary, () => _queue.remove(t)),
            ],
          ),
        ],
      ),
    );
  }
}

class _ConfirmSheet extends StatelessWidget {
  final String title;
  final String message;
  final String confirm;
  final String keep;
  const _ConfirmSheet({
    required this.title,
    required this.message,
    required this.confirm,
    required this.keep,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: _C.card,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: _C.divider),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontFamily: 'Newsreader',
              fontFamilyFallback: ['Georgia', 'serif'],
              fontSize: 26,
              height: 1.15,
              color: _C.text,
            ),
          ),
          const SizedBox(height: 8),
          Text(message, style: const TextStyle(color: _C.textSecondary)),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: _C.error,
                foregroundColor: _C.bg,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
              child: Text(confirm,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 15)),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton(
              onPressed: () => Navigator.pop(context, false),
              style: OutlinedButton.styleFrom(
                foregroundColor: _C.text,
                side: const BorderSide(color: _C.divider),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(26),
                ),
              ),
              child: Text(keep, style: const TextStyle(fontSize: 15)),
            ),
          ),
        ],
      ),
    );
  }
}