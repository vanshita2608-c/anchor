import 'package:flutter/material.dart';
import '../../core/security/key_hierarchy_manager.dart';
import '../../core/services/current_user.dart';
import '../../core/models/audit_entry.dart';
import '../../core/models/document_item.dart';
import '../../core/services/activity_service.dart';
import '../../core/services/group_service.dart';
import '../../shared/widgets/invite_card.dart';
import '../../shared/widgets/space_switcher.dart';
import '../../core/services/vault_health.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../documents/documents_screen.dart';
import '../passwords/passwords_screen.dart';
import '../emergency/emergency_screen.dart';
import '../family/activity_feed_screen.dart';
import '../family/family_screen.dart';
import '../search/search_screen.dart';
import '../sos/sos_widgets.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({Key? key}) : super(key: key);

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> with WidgetsBindingObserver {
  final GroupService _groups = GroupService();
  final VaultRepository _repo = VaultRepository();

  List<DocumentItem> _documents = [];
  int _passwordCount = 0;
  int _contactCount = 0;
  int? _healthScore;
  List<AuditEntry> _activity = [];
  bool _statsLoaded = false;
  String? _statsError;
  int _statsRequest = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repo.addListener(_loadStats);
    _groups.addListener(_loadStats);
    _loadStats();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _repo.removeListener(_loadStats);
    _groups.removeListener(_loadStats);
    super.dispose();
  }

  // Picks up anything saved from another device while the app was in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    await Future.wait([
      _loadStats(),
      _groups.load().catchError((Object e) {
        debugPrint('Group load notice: $e');
      })
    ]);
  }

  Future<void> _loadStats() async {
    // Screens still mounted during lock or sign-out have nothing to load.
    if (!KeyHierarchyManager().isVaultUnlocked) return;
    final request = ++_statsRequest;
    try {
      final docs = await _repo.fetchDocuments();
      final passwords = await _repo.fetchPasswords();
      final contacts = await _repo.fetchEmergencyContacts();
      final activity = await _repo.fetchRecentActivity();
      // A newer refresh started while this one was loading; let it win.
      if (!mounted || request != _statsRequest) return;
      setState(() {
        _documents = docs;
        _passwordCount = passwords.length;
        _contactCount = contacts.length;
        _healthScore = VaultHealth.score(
          passwordScores: passwords.map((p) => p.securityScore).toList(),
          documentCount: docs.length,
          expiredDocuments: docs.where((d) => d.isExpired).length,
        );
        _activity = activity;
        _statsLoaded = true;
        _statsError = null;
      });
    } on GroupKeyUnavailableException catch (e) {
      if (!mounted || request != _statsRequest) return;
      setState(() {
        _documents = [];
        _passwordCount = 0;
        _healthScore = null;
        _statsLoaded = true;
        _statsError = '${e.toString()} An owner or admin needs to grant it from the Family tab.';
      });
    } catch (e) {
      debugPrint('Dashboard stats notice: $e');
      if (!mounted || request != _statsRequest) return;
      setState(() => _statsError = "Couldn't update your vault. Pull down to try again.");
    }
  }

  List<DocumentItem> get _expiring {
    final list = _documents.where((d) => d.isExpiringSoon || d.isExpired).toList()..sort((a, b) => a.expiryDate!.compareTo(b.expiryDate!));
    return list;
  }

  static String _expiryText(DocumentItem doc) {
    final days = doc.daysUntilExpiry!;
    if (days < 0) return 'Expired ${-days} day${days == -1 ? '' : 's'} ago';
    if (days == 0) return 'Expires today';
    return 'Expires in $days day${days == 1 ? '' : 's'}';
  }

  String get _greeting {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _groups,
      builder: (context, _) => _buildDashboard(context),
    );
  }

  Widget _buildDashboard(BuildContext context) {
    final userName = CurrentUser.firstName;
    final group = _groups.currentGroup;
    final memberCount = group?.activeCount ?? 1;
    final groupCount = _groups.groups.length;

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      body: SafeArea(
        child: RefreshIndicator(
          color: AnchorColors.primaryNavy,
          onRefresh: _refresh,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.symmetric(horizontal: 20.0, vertical: 16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('$_greeting, $userName', style: AnchorTypography.headlineLarge),
                          const SizedBox(height: 2),
                          const SpaceSwitcher(),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Row(
                      children: [
                        _headerButton(
                          key: const ValueKey('open-search'),
                          icon: Icons.search,
                          tooltip: 'Search vault',
                          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SearchScreen())),
                        ),
                        const SizedBox(width: 8),
                        ListenableBuilder(
                          listenable: ActivityService(),
                          builder: (context, _) {
                            final unread = ActivityService().unreadCount;
                            return Stack(
                              clipBehavior: Clip.none,
                              children: [
                                _headerButton(
                                  key: const ValueKey('open-activity'),
                                  icon: Icons.groups_outlined,
                                  tooltip: 'Family activity',
                                  onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const ActivityFeedScreen())),
                                ),
                                if (unread > 0)
                                  Positioned(
                                    right: -2,
                                    top: -2,
                                    child: Container(
                                      key: const ValueKey('activity-badge'),
                                      padding: const EdgeInsets.all(5),
                                      decoration: const BoxDecoration(color: AnchorColors.ceruleanTeal, shape: BoxShape.circle),
                                      child: Text(unread > 9 ? '9+' : '$unread',
                                          style: AnchorTypography.labelMedium.copyWith(color: AnchorColors.onPrimary, fontSize: 10, fontWeight: FontWeight.bold)),
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(width: 8),
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            _headerButton(
                              key: const ValueKey('open-alerts'),
                              icon: _expiring.isEmpty ? Icons.notifications_none : Icons.notifications_active_outlined,
                              tooltip: 'Expiry alerts',
                              onTap: _showAlerts,
                            ),
                            if (_expiring.isNotEmpty)
                              Positioned(
                                right: -2,
                                top: -2,
                                child: Container(
                                  padding: const EdgeInsets.all(5),
                                  decoration: const BoxDecoration(color: AnchorColors.alertCoral, shape: BoxShape.circle),
                                  child: Text('${_expiring.length}',
                                      style: AnchorTypography.labelMedium.copyWith(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold)),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
                if (_statsError != null) ...[
                  const SizedBox(height: 10),
                  Text(_statsError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                ],
                const ActiveSosBanner(),
                for (final invite in _groups.incomingInvites) ...[
                  const SizedBox(height: 14),
                  InviteCard(invite: invite),
                ],
                const SizedBox(height: 20),

                // Hero Vault Status & Security Header Card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [AnchorColors.primaryNavy, AnchorColors.navySurface],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.18), blurRadius: 16, offset: const Offset(0, 6)),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                              child: Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AnchorColors.ceruleanTeal.withOpacity(0.2),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(Icons.verified_user_outlined, color: AnchorColors.onPrimary, size: 20),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'Zero-Knowledge Vault',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.onPrimary, fontWeight: FontWeight.bold),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                          )),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: AnchorColors.statusMint.withOpacity(0.25),
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(color: AnchorColors.statusMint.withOpacity(0.4)),
                            ),
                            child: Row(
                              children: [
                                Container(width: 6, height: 6, decoration: const BoxDecoration(color: AnchorColors.statusMint, shape: BoxShape.circle)),
                                const SizedBox(width: 6),
                                Text(_healthText, style: AnchorTypography.labelMedium.copyWith(color: AnchorColors.onPrimary, fontSize: 11, fontWeight: FontWeight.bold)),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'All credentials & document keys derived locally with AES-256-GCM.',
                        style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.onPrimary.withOpacity(0.85)),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                              decoration: BoxDecoration(
                                color: AnchorColors.onPrimary.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_statsLoaded ? _plural(_documents.length, 'Document') : '…', style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.onPrimary)),
                                  Text('Identity & Legal', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.onPrimary.withValues(alpha: 0.75), fontSize: 11)),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                              decoration: BoxDecoration(
                                color: AnchorColors.onPrimary.withOpacity(0.08),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(_statsLoaded ? _plural(_passwordCount, 'Password') : '…', style: AnchorTypography.titleSmall.copyWith(color: AnchorColors.onPrimary)),
                                  Text('Encrypted Vault', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.onPrimary.withValues(alpha: 0.75), fontSize: 11)),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Quick Action Grid Bar
                Text('Quick Add & Scan', style: AnchorTypography.titleMedium),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _buildQuickActionButton(
                      context: context,
                      icon: Icons.note_add_outlined,
                      label: 'Document',
                      color: AnchorColors.primaryNavy,
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DocumentsScreen())),
                    ),
                    _buildQuickActionButton(
                      context: context,
                      icon: Icons.key_outlined,
                      label: 'Password',
                      color: AnchorColors.ceruleanTeal,
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PasswordsScreen())),
                    ),
                    _buildQuickActionButton(
                      context: context,
                      icon: Icons.document_scanner,
                      label: 'Scan OCR',
                      color: AnchorColors.statusMint,
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DocumentsScreen(initialScan: true))),
                    ),
                    _buildQuickActionButton(
                      context: context,
                      icon: Icons.health_and_safety_outlined,
                      label: 'Emergency',
                      color: AnchorColors.alertCoral,
                      onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EmergencyScreen())),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // Expiring Soon Banner Alert
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: AnchorColors.cardCreamElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AnchorColors.borderSand),
                    boxShadow: [
                      BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.03), blurRadius: 8, offset: const Offset(0, 3)),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: AnchorColors.alertCoral.withOpacity(0.12),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.warning_amber_rounded, color: AnchorColors.alertCoral, size: 20),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _expiring.isEmpty ? 'Expiring Soon' : 'Expiring Soon (${_expiring.length})',
                            style: AnchorTypography.titleMedium.copyWith(color: AnchorColors.alertCoral),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      if (_expiring.isEmpty)
                        Text(
                          'Nothing is expiring soon. Add documents with expiry dates and Anchor will remind you here.',
                          style: AnchorTypography.bodySmall,
                        )
                      else
                        for (final (index, doc) in _expiring.take(3).indexed) ...[
                          if (index > 0) const Divider(color: AnchorColors.borderSand, height: 16),
                          _buildExpiryTile(doc.title, _expiryText(doc), Icons.event_busy_outlined),
                        ],
                    ],
                  ),
                ),
                const SizedBox(height: 24),

                // Vault Metrics Grid
                Row(
                  children: [
                    Expanded(
                      child: _buildMetricCard(
                        title: 'Documents',
                        count: _statsLoaded ? '${_documents.length} Item${_documents.length == 1 ? '' : 's'}' : '…',
                        icon: Icons.folder_special_outlined,
                        subtitle: 'ID, Legal, Medical',
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DocumentsScreen())),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: _buildMetricCard(
                        title: 'Passwords',
                        count: _statsLoaded ? '$_passwordCount Saved' : '…',
                        icon: Icons.key_outlined,
                        subtitle: 'OTT, Wi-Fi, Utilities',
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PasswordsScreen())),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: _buildMetricCard(
                        title: group == null ? 'Family Groups' : 'Group Members',
                        count: group == null
                            ? (groupCount == 0 ? 'Create one' : '$groupCount Group${groupCount == 1 ? '' : 's'}')
                            : '$memberCount ${memberCount == 1 ? 'Person' : 'People'}',
                        icon: Icons.group_outlined,
                        subtitle: 'Owner, Admin, Member',
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const FamilyScreen())),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: _buildMetricCard(
                        title: 'Emergency',
                        count: !_statsLoaded ? '…' : (_contactCount == 0 ? 'Set up' : _plural(_contactCount, 'Contact')),
                        icon: Icons.health_and_safety_outlined,
                        subtitle: 'Contacts & Legacy',
                        onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const EmergencyScreen())),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 24),

                // Recent Audit Activity Log
                Text('Recent Vault Activity', style: AnchorTypography.titleMedium),
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: AnchorColors.cardCreamElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AnchorColors.borderSand),
                  ),
                  child: _activity.isEmpty
                      ? _buildActivityTile('No activity yet', 'Items you add or share will show up here', Icons.history)
                      : Column(
                          children: [
                            for (final (index, entry) in _activity.indexed) ...[
                              if (index > 0) const Divider(color: AnchorColors.borderSand, height: 1),
                              _buildActivityTile(
                                entry.label,
                                '${CurrentUser.displayName} • ${AuditEntry.timeAgo(entry.createdAt)}',
                                Icons.history,
                              ),
                            ],
                          ],
                        ),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _headerButton({required Key key, required IconData icon, required String tooltip, required VoidCallback onTap}) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        key: key,
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AnchorColors.creamBox,
            shape: BoxShape.circle,
            border: Border.all(color: AnchorColors.borderSand),
          ),
          child: Icon(icon, color: AnchorColors.primaryNavy, size: 22),
        ),
      ),
    );
  }

  void _showAlerts() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AnchorColors.cardCreamElevated,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Expiry Alerts', style: AnchorTypography.headlineMedium),
            const SizedBox(height: 12),
            if (_expiring.isEmpty)
              Text('Nothing expires in the next 30 days.', style: AnchorTypography.bodySmall)
            else
              for (final doc in _expiring) ...[
                _buildExpiryTile(doc.title, _expiryText(doc), Icons.event_busy_outlined),
                const SizedBox(height: 12),
              ],
          ],
        ),
      ),
    );
  }

  static String _plural(int count, String noun) => '$count $noun${count == 1 ? '' : 's'}';

  String get _healthText {
    if (!_statsLoaded) return '…';
    final score = _healthScore;
    return score == null ? 'Add items' : '$score% Health';
  }

  Widget _buildQuickActionButton({
    required BuildContext context,
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: color.withOpacity(0.12),
              shape: BoxShape.circle,
              border: Border.all(color: color.withOpacity(0.3), width: 1.2),
            ),
            child: Icon(icon, color: color, size: 24),
          ),
          const SizedBox(height: 8),
          Text(label, style: AnchorTypography.bodySmall.copyWith(fontWeight: FontWeight.w600, color: AnchorColors.textPrimary)),
        ],
      ),
    );
  }

  Widget _buildExpiryTile(String title, String subtitle, IconData icon) {
    return Row(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AnchorColors.creamBox,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, size: 18, color: AnchorColors.primaryNavy),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: AnchorTypography.titleSmall),
              Text(subtitle, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral, fontWeight: FontWeight.bold)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMetricCard({
    required String title,
    required String count,
    required IconData icon,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        key: ValueKey('metric-$title'),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AnchorColors.cardCreamElevated,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AnchorColors.borderSand),
          boxShadow: [
            BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AnchorColors.primaryNavy.withOpacity(0.08),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: AnchorColors.primaryNavy, size: 20),
                ),
                const Icon(Icons.arrow_forward, size: 16, color: AnchorColors.textMuted),
              ],
            ),
            const SizedBox(height: 12),
            // One line each, so every card is exactly the same height.
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: AnchorTypography.titleMedium),
            const SizedBox(height: 2),
            Text(count, maxLines: 1, overflow: TextOverflow.ellipsis, style: AnchorTypography.statNumber.copyWith(fontSize: 18)),
            const SizedBox(height: 4),
            Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: AnchorTypography.bodySmall),
          ],
        ),
      ),
    );
  }

  Widget _buildActivityTile(String title, String subtitle, IconData icon) {
    return Material(
      type: MaterialType.transparency,
      child: ListTile(
        leading: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AnchorColors.creamBox,
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 18, color: AnchorColors.primaryNavy),
        ),
        title: Text(title, style: AnchorTypography.titleSmall),
        subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
      ),
    );
  }
}
