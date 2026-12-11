import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../core/services/activity_service.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

/// Who changed what in the user's groups. Updates live while open.
class ActivityFeedScreen extends StatefulWidget {
  /// Null shows every group the user is in.
  final String? groupId;
  final String? title;
  const ActivityFeedScreen({super.key, this.groupId, this.title});

  @override
  State<ActivityFeedScreen> createState() => _ActivityFeedScreenState();
}

class _ActivityFeedScreenState extends State<ActivityFeedScreen> {
  final ActivityService _activity = ActivityService();
  List<ActivityEvent>? _events;
  String? _error;
  int _seenUnread = -1;

  @override
  void initState() {
    super.initState();
    _activity.addListener(_onActivity);
    _load();
  }

  @override
  void dispose() {
    _activity.removeListener(_onActivity);
    super.dispose();
  }

  void _onActivity() {
    // A live event arrived: reload so it appears at the top.
    if (_activity.unreadCount != _seenUnread && _activity.unreadCount > 0) _load();
  }

  Future<void> _load() async {
    try {
      final events = await _activity.fetchFeed(groupId: widget.groupId, limit: 50);
      _activity.markAllRead();
      _seenUnread = 0;
      if (!mounted) return;
      setState(() {
        _events = events;
        _error = null;
      });
    } catch (e) {
      debugPrint('Activity feed notice: $e');
      if (mounted) setState(() => _error = "Couldn't load activity. Pull down to try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    final events = _events;
    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(title: Text(widget.title ?? 'Family Activity', style: AnchorTypography.headlineMedium)),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(color: AnchorColors.ceruleanTint, borderRadius: BorderRadius.circular(12)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(_activity.isListening ? Icons.wifi_tethering : Icons.lock_outline, color: AnchorColors.ceruleanTeal, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '${_activity.isListening ? 'Live. ' : ''}Item names are encrypted with the group key. '
                      'The server only sees that something changed, never what.',
                      style: AnchorTypography.bodySmall,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            if (_error != null) Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
            if (events == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy)),
              )
            else if (events != null && events.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Column(
                  children: [
                    const Icon(Icons.history, size: 40, color: AnchorColors.textMuted),
                    const SizedBox(height: 8),
                    Text('No activity yet', style: AnchorTypography.titleSmall),
                    const SizedBox(height: 4),
                    Text('Changes to shared groups appear here, and members get notified.',
                        textAlign: TextAlign.center, style: AnchorTypography.bodySmall),
                  ],
                ),
              )
            else if (events != null)
              for (final e in events) ActivityTile(event: e, showGroup: widget.groupId == null),
          ],
        ),
      ),
    );
  }
}

/// One line of activity.
class ActivityTile extends StatelessWidget {
  final ActivityEvent event;
  final bool showGroup;
  const ActivityTile({super.key, required this.event, this.showGroup = true});

  static IconData iconFor(ActivityEvent e) => switch (e.action) {
        'ITEM_ADDED' => e.itemType == 'PASSWORD' ? Icons.key : Icons.note_add_outlined,
        'ITEM_EDITED' => Icons.edit_outlined,
        'ITEM_DELETED' => Icons.delete_outline,
        'ITEM_MOVED_IN' => Icons.move_to_inbox_outlined,
        'ITEM_MOVED_OUT' => Icons.outbox_outlined,
        'MEMBER_JOINED' => Icons.person_add_alt_outlined,
        'MEMBER_LEFT' || 'MEMBER_REMOVED' => Icons.person_remove_outlined,
        'ACCESS_GRANTED' => Icons.verified_user_outlined,
        'KEY_ROTATED' => Icons.autorenew,
        'SOS_ALERT' => Icons.sos,
        'SOS_RESOLVED' => Icons.health_and_safety_outlined,
        _ => Icons.history,
      };

  static String when(DateTime t) {
    final local = t.toLocal();
    final diff = DateTime.now().difference(local);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes} min ago';
    if (diff.inDays < 1) return '${diff.inHours} h ago';
    if (diff.inDays < 7) return DateFormat('EEE, h:mm a').format(local);
    return DateFormat('d MMM yyyy').format(local);
  }

  @override
  Widget build(BuildContext context) {
    final destructive = const {'ITEM_DELETED', 'MEMBER_REMOVED', 'SOS_ALERT'}.contains(event.action);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AnchorColors.cardCreamElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AnchorColors.borderSand),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 18,
            backgroundColor: destructive ? AnchorColors.alertCoralLight : AnchorColors.creamBox,
            child: Icon(iconFor(event), size: 18, color: destructive ? AnchorColors.alertCoral : AnchorColors.primaryNavy),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(event.feedText, style: AnchorTypography.bodyMedium),
                const SizedBox(height: 3),
                Text(
                  [if (showGroup) event.groupName, when(event.createdAt)].join(' · '),
                  style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The last few changes in one group, with a link to all of them.
class GroupActivityPreview extends StatefulWidget {
  final String groupId;
  final String groupName;
  const GroupActivityPreview({super.key, required this.groupId, required this.groupName});

  @override
  State<GroupActivityPreview> createState() => _GroupActivityPreviewState();
}

class _GroupActivityPreviewState extends State<GroupActivityPreview> {
  final ActivityService _activity = ActivityService();
  List<ActivityEvent> _events = const [];

  @override
  void initState() {
    super.initState();
    _activity.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _activity.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final events = await _activity.fetchFeed(groupId: widget.groupId, limit: 3);
      if (mounted) setState(() => _events = events);
    } catch (e) {
      debugPrint('Group activity notice: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Recent Activity', style: AnchorTypography.titleMedium),
            TextButton(
              key: const ValueKey('group-activity-all'),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => ActivityFeedScreen(groupId: widget.groupId, title: '${widget.groupName} Activity')),
              ),
              child: Text('See All', style: AnchorTypography.labelLarge.copyWith(color: AnchorColors.ceruleanTeal)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (_events.isEmpty)
          Text('Nothing yet. Members are notified when anyone adds, edits or removes something here.',
              style: AnchorTypography.bodySmall)
        else
          for (final e in _events) ActivityTile(event: e, showGroup: false),
      ],
    );
  }
}
