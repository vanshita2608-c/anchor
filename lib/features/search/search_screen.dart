import 'package:flutter/material.dart';
import '../../core/models/document_item.dart';
import '../../core/models/password_item.dart';
import '../../core/services/vault_repository.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';
import '../documents/documents_screen.dart';
import '../passwords/passwords_screen.dart';

/// Searches the vault on the device, after decryption. Nothing typed here or
/// found here is sent to a server or an AI service.
class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final _queryController = TextEditingController();
  final _repo = VaultRepository();

  List<DocumentItem> _documents = [];
  List<PasswordItem> _passwords = [];
  bool _loading = true;
  String? _error;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _queryController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final docs = await _repo.fetchDocuments();
      final pwds = await _repo.fetchPasswords();
      if (!mounted) return;
      setState(() {
        _documents = docs;
        _passwords = pwds;
        _loading = false;
      });
    } catch (e) {
      debugPrint('Search load notice: $e');
      if (mounted) {
        setState(() {
          _loading = false;
          _error = "Couldn't load your vault.";
        });
      }
    }
  }

  static const _stopWords = {'my', 'the', 'a', 'an', 'of', 'for', 'when', 'does', 'is', 'show', 'me', 'all', 'and', 's'};

  List<String> get _tokens => _query
      .toLowerCase()
      .split(RegExp(r"[^a-z0-9]+"))
      .where((t) => t.isNotEmpty && !_stopWords.contains(t))
      .toList();

  bool get _asksAboutExpiry => _tokens.any((t) => t.startsWith('expir') || t == 'renew' || t == 'due');

  static bool _matchesAll(List<String> tokens, String haystack) {
    final text = haystack.toLowerCase();
    return tokens.every(text.contains);
  }

  List<DocumentItem> get _docResults {
    if (_tokens.isEmpty) return [];
    final expiry = _asksAboutExpiry;
    final rest = _tokens.where((t) => !(t.startsWith('expir') || t == 'renew' || t == 'due' || t == 'soon' || t == 'month' || t == 'this')).toList();
    return _documents.where((d) {
      if (expiry && !(d.isExpiringSoon || d.isExpired)) return false;
      if (rest.isEmpty) return expiry;
      return _matchesAll(rest, '${d.title} ${d.category} ${d.holderName} ${d.idNumber}');
    }).toList();
  }

  List<PasswordItem> get _passwordResults {
    if (_tokens.isEmpty || _asksAboutExpiry) return [];
    return _passwords.where((p) => _matchesAll(_tokens, '${p.websiteTitle} ${p.username} ${p.category}')).toList();
  }

  void _search(String query) => setState(() => _query = query);

  static String _formatDate(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  @override
  Widget build(BuildContext context) {
    final docs = _docResults;
    final pwds = _passwordResults;

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(title: Text('Search Vault', style: AnchorTypography.headlineLarge)),
      body: ListView(
        padding: const EdgeInsets.all(20.0),
        children: [
          TextField(
            controller: _queryController,
            autofocus: true,
            onChanged: _search,
            textInputAction: TextInputAction.search,
            style: AnchorTypography.bodyLarge,
            decoration: InputDecoration(
              hintText: 'e.g. "passport" or "expiring"',
              prefixIcon: const Icon(Icons.search, color: AnchorColors.ceruleanTeal),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close, color: AnchorColors.textMuted),
                      onPressed: () {
                        _queryController.clear();
                        _search('');
                      },
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(Icons.lock_outline, size: 14, color: AnchorColors.statusMint),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Searched on this device after decryption. Nothing you type leaves your phone.',
                  style: AnchorTypography.bodySmall.copyWith(fontSize: 11, color: AnchorColors.statusMint),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          if (_loading)
            const Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy))
          else if (_error != null)
            Text(_error!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral))
          else if (_query.trim().isEmpty) ...[
            Text('Try', style: AnchorTypography.titleMedium),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: ['Passport', 'Expiring soon', 'Insurance', 'Wi-Fi', 'Medical'].map(_buildChip).toList(),
            ),
          ] else if (docs.isEmpty && pwds.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 24),
              child: Center(child: Text('No matches for "$_query"', style: AnchorTypography.bodyMedium)),
            )
          else ...[
            if (docs.isNotEmpty) ...[
              Text('Documents (${docs.length})', style: AnchorTypography.titleMedium),
              const SizedBox(height: 8),
              ...docs.map((d) => _resultTile(
                    icon: Icons.description_outlined,
                    title: d.title,
                    subtitle: [
                      d.category,
                      if (d.holderName.isNotEmpty) d.holderName,
                      if (d.expiryDate != null) '${d.isExpired ? 'Expired' : 'Expires'} ${_formatDate(d.expiryDate!)}',
                    ].join(' • '),
                    alert: d.isExpired || d.isExpiringSoon,
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const DocumentsScreen())),
                  )),
              const SizedBox(height: 16),
            ],
            if (pwds.isNotEmpty) ...[
              Text('Passwords (${pwds.length})', style: AnchorTypography.titleMedium),
              const SizedBox(height: 8),
              ...pwds.map((p) => _resultTile(
                    icon: Icons.key_outlined,
                    title: p.websiteTitle,
                    subtitle: [p.category, if (p.username.isNotEmpty) p.username].join(' • '),
                    onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PasswordsScreen())),
                  )),
            ],
          ],
        ],
      ),
    );
  }

  Widget _resultTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool alert = false,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: AnchorColors.cardCreamElevated,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: alert ? AnchorColors.alertCoral.withValues(alpha: 0.5) : AnchorColors.borderSand),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          onTap: onTap,
          leading: Icon(icon, color: AnchorColors.primaryNavy),
          title: Text(title, style: AnchorTypography.titleSmall),
          subtitle: Text(subtitle, style: AnchorTypography.bodySmall),
          trailing: const Icon(Icons.arrow_forward_ios, size: 14, color: AnchorColors.textMuted),
        ),
      ),
    );
  }

  Widget _buildChip(String text) {
    return ActionChip(
      label: Text(text, style: AnchorTypography.bodySmall),
      backgroundColor: AnchorColors.creamBox,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AnchorColors.borderSand),
      ),
      onPressed: () {
        _queryController.text = text;
        _search(text);
      },
    );
  }
}
