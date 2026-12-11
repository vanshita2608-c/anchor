import 'dart:io';
import 'package:flutter/material.dart';
import '../../core/security/key_hierarchy_manager.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:image_picker/image_picker.dart';
import 'package:file_picker/file_picker.dart';
import '../../core/models/document_item.dart';
import '../../core/services/current_user.dart';
import '../../core/services/document_ai_service.dart';
import '../../core/services/group_service.dart';
import '../../core/services/on_device_scanner.dart';
import '../../core/services/vault_repository.dart';
import '../../shared/widgets/server_view_sheet.dart';
import '../../core/theme/anchor_colors.dart';
import '../../core/theme/anchor_typography.dart';

class DocumentsScreen extends StatefulWidget {
  final bool initialScan;

  const DocumentsScreen({
    Key? key,
    this.initialScan = false,
  }) : super(key: key);

  @override
  State<DocumentsScreen> createState() => _DocumentsScreenState();
}

class _DocumentsScreenState extends State<DocumentsScreen> {
  final VaultRepository _repo = VaultRepository();
  String _selectedCategory = 'All';
  bool _isAnalyzing = false;
  bool _isDecrypting = false;
  bool _scanOnDevice = false;

  final List<String> _categories = [
    'All',
    'Identity',
    'Financial & Legal',
    'Education',
    'Medical',
    'Household',
  ];

  List<DocumentItem> _documents = [];
  bool _isLoading = true;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadDocuments();
    // The Vault tab stays alive in the nav shell; refresh when documents are added elsewhere.
    _repo.addListener(_loadDocuments);
    GroupService().addListener(_loadDocuments);
    if (widget.initialScan) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _triggerAiOcrScan(ImageSource.camera);
      });
    }
  }

  @override
  void dispose() {
    _repo.removeListener(_loadDocuments);
    GroupService().removeListener(_loadDocuments);
    super.dispose();
  }

  Future<void> _loadDocuments() async {
    if (!mounted || !KeyHierarchyManager().isVaultUnlocked) return;
    setState(() {
      _isLoading = true;
      _loadError = null;
    });
    try {
      final docs = await _repo.fetchDocuments();
      if (mounted) setState(() => _documents = docs);
    } on GroupKeyUnavailableException catch (e) {
      if (mounted) {
        setState(() {
          _documents = [];
          _loadError = '$e An owner or admin needs to grant it.';
        });
      }
    } catch (e) {
      debugPrint('Load documents notice: $e');
      if (mounted) setState(() => _loadError = "Couldn't load your documents.");
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  /// Viewers, and members still waiting for access, can't add to a group.
  bool _canAdd() {
    final groups = GroupService();
    if (groups.canAddToCurrentSpace) return true;
    _showScanError(groups.currentGroup?.hasKey == false
        ? 'Waiting for access to ${groups.currentSpaceName}.'
        : 'Your role in ${groups.currentSpaceName} can only view items.');
    return false;
  }

  Future<void> _triggerAiOcrScan([ImageSource source = ImageSource.gallery]) async {
    if (!_canAdd()) return;
    final String? path;
    try {
      final pickedFile = await ImagePicker().pickImage(source: source, imageQuality: 85);
      path = pickedFile?.path;
    } on PlatformException catch (e) {
      debugPrint('Image picker notice: ${e.code} ${e.message}');
      // No camera (e.g. the iOS Simulator): let the user pick a photo instead.
      if (source == ImageSource.camera && e.code == 'no_available_camera') {
        return _triggerAiOcrScan(ImageSource.gallery);
      }
      final denied = e.code == 'camera_access_denied' || e.code == 'photo_access_denied';
      _showScanError(denied
          ? 'Anchor needs permission for this. Allow it in iPhone Settings > Anchor.'
          : "Couldn't open the ${source == ImageSource.camera ? 'camera' : 'photo gallery'}.");
      return;
    }
    if (path != null) await _analyzeAndReview(path);
  }

  Future<void> _triggerFilePicker() async {
    if (!_canAdd()) return;
    final String? path;
    try {
      final fileResult = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['jpg', 'png', 'jpeg', 'pdf'],
      );
      path = fileResult?.files.single.path;
    } on PlatformException catch (e) {
      debugPrint('File picker notice: ${e.code} ${e.message}');
      _showScanError("Couldn't open your files.");
      return;
    }
    if (path != null) await _analyzeAndReview(path);
  }

  /// Runs the AI scan. If it fails, explains why and opens the manual form so
  /// the user can still add the document.
  Future<void> _analyzeAndReview(String path) async {
    if (!mounted) return;
    final Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (e) {
      _showScanError("Couldn't read that file. Please try another one.");
      return;
    }
    if (bytes.length > _maxFileBytes) {
      _showScanError('That file is larger than 50 MB. Please choose a smaller one.');
      return;
    }
    final file = _PickedFile(bytes, mimeTypeFor(path));
    final onDevice = await OnDeviceScanner.instance.isPreferred();
    setState(() {
      _isAnalyzing = true;
      _scanOnDevice = onDevice;
    });
    try {
      final result = onDevice
          ? await OnDeviceScanner.instance.scan(path)
          : await DocumentAiService.instance.analyzeDocument(imageBytes: bytes, mimeType: file.mimeType);
      if (!mounted) return;
      setState(() => _isAnalyzing = false);
      _showAiReviewDialog(result, file, onDevice: onDevice);
    } catch (e) {
      debugPrint('Document scan notice: $e');
      if (!mounted) return;
      setState(() => _isAnalyzing = false);
      _showScanError(e is DocumentAiException ? e.message : "Couldn't scan this document.");
      _showDocumentForm(fromScan: true, file: file);
    }
  }

  static const int _maxFileBytes = 50 * 1024 * 1024;

  static String mimeTypeFor(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.png')) return 'image/png';
    return 'image/jpeg';
  }

  void _afterSave(bool fileSaved, {bool hadFile = true}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(!hadFile || fileSaved
            ? 'Document encrypted & saved to Vault!'
            : "Details saved, but the original file couldn't be uploaded."),
        backgroundColor: !hadFile || fileSaved ? AnchorColors.creamBox : AnchorColors.alertCoral,
      ),
    );
  }

  void _showScanError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AnchorColors.alertCoral),
    );
  }

  void _showAiReviewDialog(DocumentAiResult aiResult, _PickedFile file, {bool onDevice = false}) {
    final titleCtrl = TextEditingController(text: aiResult.title);
    final holderCtrl = TextEditingController(text: aiResult.holderName);
    final numberCtrl = TextEditingController(text: aiResult.documentNumber);
    final expiryCtrl = TextEditingController(text: aiResult.expiryDate ?? '');
    final summaryCtrl = TextEditingController(text: aiResult.summary);
    String selectedCategory = aiResult.category;
    bool saving = false;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return AlertDialog(
              backgroundColor: AnchorColors.cardCreamElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: AnchorColors.borderSand),
              ),
              title: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AnchorColors.statusMint.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.auto_awesome, color: AnchorColors.statusMint),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Scanned Details', style: AnchorTypography.titleMedium.copyWith(fontWeight: FontWeight.bold)),
                        Text(onDevice ? 'Read on this iPhone (Apple Vision). Nothing uploaded.' : 'Read by Gemini AI (cloud)',
                            style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.ceruleanTeal)),
                      ],
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Check the details below before saving. Scanning can misread small print.',
                      style: AnchorTypography.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: titleCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(
                        labelText: 'Document Title',
                        prefixIcon: Icon(Icons.title_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: _categories.contains(selectedCategory) ? selectedCategory : 'Financial & Legal',
                      decoration: const InputDecoration(
                        labelText: 'AI Smart Category',
                        prefixIcon: Icon(Icons.category_outlined),
                      ),
                      items: _categories.where((c) => c != 'All').map((cat) {
                        return DropdownMenuItem(value: cat, child: Text(cat));
                      }).toList(),
                      onChanged: (val) {
                        if (val != null) setModalState(() => selectedCategory = val);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: holderCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(
                        labelText: 'Document Holder Name',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: numberCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(
                        labelText: 'Document / Policy Number',
                        prefixIcon: Icon(Icons.pin_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: expiryCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(
                        labelText: 'Expiry Date',
                        prefixIcon: Icon(Icons.calendar_today_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: summaryCtrl,
                      maxLines: 2,
                      style: AnchorTypography.bodySmall,
                      decoration: const InputDecoration(
                        labelText: 'AI Summary',
                        prefixIcon: Icon(Icons.notes_outlined),
                      ),
                    ),
                    if (aiResult.tags.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 6,
                        children: aiResult.tags.map((t) {
                          return Chip(
                            label: Text('#$t', style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.primaryNavy)),
                            backgroundColor: AnchorColors.bgWarmCream,
                            side: BorderSide.none,
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  child: Text('Discard', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
                ),
                ElevatedButton(
                  onPressed: saving
                      ? null
                      : () async {
                          DateTime? parsedExpiry;
                          final expiryText = expiryCtrl.text.trim();
                          if (expiryText.isNotEmpty && expiryText != 'N/A') {
                            parsedExpiry = parseDocumentDate(expiryText);
                            if (parsedExpiry == null) {
                              _showScanError('Enter the expiry date like 20 Nov 2026.');
                              return;
                            }
                          }
                          setModalState(() => saving = true);
                          try {
                            final fileSaved = await _repo.addDocument(
                              title: titleCtrl.text.trim().isNotEmpty ? titleCtrl.text.trim() : 'Scanned Document',
                              category: selectedCategory,
                              holderName: holderCtrl.text.trim(),
                              idNumber: numberCtrl.text.trim(),
                              expiryDate: parsedExpiry,
                              fileBytes: file.bytes,
                              mimeType: file.mimeType,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            await _loadDocuments();
                            _afterSave(fileSaved);
                          } catch (e) {
                            debugPrint('Save scanned document notice: $e');
                            setModalState(() => saving = false);
                            _showScanError("Couldn't save the document. Please try again.");
                          }
                        },
                  child: saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                      : Text('Encrypt & Save', style: AnchorTypography.buttonText),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showAddDocumentSheet() {
    if (!_canAdd()) return;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      backgroundColor: AnchorColors.cardWhite,
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Add Document to Vault', style: AnchorTypography.headlineMedium),
              const SizedBox(height: 16),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AnchorColors.primaryNavy.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.camera_alt_outlined, color: AnchorColors.primaryNavy),
                ),
                title: Text('Scan Document with Camera (AI OCR)', style: AnchorTypography.titleSmall),
                subtitle: Text('Auto-extract names, numbers & expiry dates using Gemini AI', style: AnchorTypography.bodySmall),
                onTap: () {
                  Navigator.pop(ctx);
                  _triggerAiOcrScan(ImageSource.camera);
                },
              ),
              const Divider(color: AnchorColors.borderSand),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AnchorColors.ceruleanTeal.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.photo_library_outlined, color: AnchorColors.ceruleanTeal),
                ),
                title: Text('Select Image from Photo Gallery', style: AnchorTypography.titleSmall),
                subtitle: Text('Run AI intelligence OCR on existing photo', style: AnchorTypography.bodySmall),
                onTap: () {
                  Navigator.pop(ctx);
                  _triggerAiOcrScan(ImageSource.gallery);
                },
              ),
              const Divider(color: AnchorColors.borderSand),
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: AnchorColors.statusMint.withOpacity(0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.upload_file_outlined, color: AnchorColors.statusMint),
                ),
                title: Text('Upload PDF or Document File', style: AnchorTypography.titleSmall),
                subtitle: Text('Upload files directly from device storage', style: AnchorTypography.bodySmall),
                onTap: () {
                  Navigator.pop(ctx);
                  _triggerFilePicker();
                },
              ),
              const Divider(color: AnchorColors.borderSand),
              ListTile(
                leading: const Icon(Icons.note_add_outlined, color: AnchorColors.ceruleanTeal),
                title: Text('Enter Document Details Manually', style: AnchorTypography.titleSmall),
                subtitle: Text('Add the document information manually', style: AnchorTypography.bodySmall),
                onTap: () {
                  Navigator.pop(ctx);
                  _showDocumentForm(fromScan: false);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  void _showDocumentForm({required bool fromScan, _PickedFile? file, DocumentItem? existing}) {
    final groups = GroupService();
    final titleCtrl = TextEditingController(text: existing?.title);
    final nameCtrl = TextEditingController(text: existing?.holderName ?? CurrentUser.displayName);
    final idCtrl = TextEditingController(text: existing?.idNumber);
    String category = existing != null && _categories.contains(existing.category)
        ? existing.category
        : (_selectedCategory == 'All' ? 'Identity' : _selectedCategory);
    DateTime? expiry = existing?.expiryDate;
    String? space = existing?.familyId ?? groups.currentSpaceId;
    bool saving = false;
    String? formError;

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> save() async {
              if (titleCtrl.text.trim().isEmpty) {
                setDialogState(() => formError = 'Please enter a document title.');
                return;
              }
              setDialogState(() {
                saving = true;
                formError = null;
              });
              try {
                if (existing != null) {
                  await _repo.updateDocument(
                    existing,
                    title: titleCtrl.text.trim(),
                    category: category,
                    holderName: nameCtrl.text.trim(),
                    idNumber: idCtrl.text.trim(),
                    expiryDate: expiry,
                    moveToSpace: space,
                    move: true,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadDocuments();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(space != groups.currentSpaceId
                          ? 'Moved to ${groups.groupById(space)?.name ?? 'Personal'}'
                          : 'Changes saved'),
                      backgroundColor: AnchorColors.creamBox,
                    ));
                  }
                  return;
                }
                final fileSaved = await _repo.addDocument(
                  title: titleCtrl.text.trim(),
                  category: category,
                  holderName: nameCtrl.text.trim(),
                  idNumber: idCtrl.text.trim(),
                  expiryDate: expiry,
                  fileBytes: file?.bytes,
                  mimeType: file?.mimeType,
                  spaceId: space,
                  currentSpace: false,
                );
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadDocuments();
                _afterSave(fileSaved, hadFile: file != null);
              } catch (e) {
                debugPrint('Save document notice: $e');
                setDialogState(() {
                  saving = false;
                  formError = "Couldn't save the document. Please try again.";
                });
              }
            }

            return AlertDialog(
              backgroundColor: AnchorColors.cardCreamElevated,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: const BorderSide(color: AnchorColors.borderSand),
              ),
              title: Row(
                children: [
                  Icon(fromScan ? Icons.document_scanner : Icons.note_add_outlined, color: AnchorColors.statusMint),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      existing != null ? 'Edit Document' : (fromScan ? 'Scan Document' : 'Add New Document'),
                      style: AnchorTypography.headlineMedium,
                    ),
                  ),
                ],
              ),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Holder name and ID number are encrypted on this device before they are saved.',
                      style: AnchorTypography.bodySmall,
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: titleCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'Document Title (e.g. Passport)'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'Document Holder'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: idCtrl,
                      style: AnchorTypography.bodyLarge,
                      decoration: const InputDecoration(labelText: 'ID / Reference Number'),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      value: category,
                      decoration: const InputDecoration(labelText: 'Category'),
                      items: _categories.where((c) => c != 'All').map((c) => DropdownMenuItem(value: c, child: Text(c))).toList(),
                      onChanged: (val) => setDialogState(() => category = val!),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: expiry ?? now,
                          firstDate: DateTime(now.year - 10),
                          lastDate: DateTime(now.year + 50),
                        );
                        if (picked != null) setDialogState(() => expiry = picked);
                      },
                      icon: const Icon(Icons.event_outlined, color: AnchorColors.primaryNavy),
                      label: Text(
                        expiry == null ? 'Expiry Date (Optional)' : 'Expires ${_formatDate(expiry!)}',
                        style: AnchorTypography.bodyMedium,
                      ),
                    ),
                    if (expiry != null)
                      TextButton(
                        onPressed: () => setDialogState(() => expiry = null),
                        child: Text('Clear expiry date', style: AnchorTypography.bodySmall),
                      ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String?>(
                      key: const ValueKey('document-space'),
                      initialValue: space,
                      decoration: const InputDecoration(labelText: 'Space'),
                      items: [
                        const DropdownMenuItem<String?>(value: null, child: Text('Personal (only me)')),
                        for (final g in groups.writableGroups) DropdownMenuItem<String?>(value: g.id, child: Text(g.name)),
                      ],
                      onChanged: (val) => setDialogState(() => space = val),
                    ),
                    if (formError != null) ...[
                      const SizedBox(height: 12),
                      Text(formError!, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral)),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  child: Text('Cancel', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
                ),
                ElevatedButton(
                  onPressed: saving ? null : save,
                  child: saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: AnchorColors.onPrimary))
                      : Text(existing != null ? 'Save Changes' : 'Save to Vault', style: AnchorTypography.buttonText),
                ),
              ],
            );
          },
        );
      },
    );
  }

  void _showDocumentDetails(DocumentItem doc) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      backgroundColor: AnchorColors.cardCreamElevated,
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AnchorColors.creamBox,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_iconFor(doc.category), color: AnchorColors.primaryNavy, size: 28),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(doc.title, style: AnchorTypography.headlineMedium),
                        Text(doc.category, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.ceruleanTeal)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              const Divider(color: AnchorColors.borderSand),
              const SizedBox(height: 12),
              if (doc.holderName.isNotEmpty)
                _buildDetailRow(Icons.person_outline, 'Document Holder', doc.holderName),
              if (doc.idNumber.isNotEmpty)
                _buildDetailRow(Icons.pin_outlined, 'Reference / ID Number', doc.idNumber),
              _buildDetailRow(
                Icons.calendar_today_outlined,
                'Expiry Date',
                doc.expiryDate != null ? _formatDate(doc.expiryDate!) : 'N/A',
              ),
              const SizedBox(height: 24),
              if (doc.hasFile)
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.lock_open_outlined, color: AnchorColors.primaryNavy),
                        label: Text('Decrypt File', style: AnchorTypography.bodyMedium),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openFile(doc);
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.primaryNavy, foregroundColor: AnchorColors.onPrimary),
                        icon: const Icon(Icons.share_outlined, color: AnchorColors.onPrimary),
                        label: Text('Share', style: AnchorTypography.buttonText),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _shareFile(doc);
                        },
                      ),
                    ),
                  ],
                )
              else
                Text(
                  'Only the details were saved for this document, not the original file.',
                  style: AnchorTypography.bodySmall,
                ),
              const SizedBox(height: 8),
              Center(
                child: TextButton.icon(
                  key: const ValueKey('server-view-document'),
                  onPressed: () => showServerViewSheet(context, () async {
                    final raw = await _repo.serverViewOfDocument(doc);
                    return <ServerViewRow>[
                      (label: 'Title', youSee: doc.title, serverStores: raw['title']!),
                      (
                        label: 'Holder & ID number',
                        youSee: [doc.holderName, doc.idNumber].where((x) => x.isNotEmpty).join(' • '),
                        serverStores: raw['encrypted_metadata_blob']!,
                      ),
                      if (doc.hasFile)
                        (label: 'Original file', youSee: 'Your ${doc.mimeType == 'application/pdf' ? 'PDF' : 'photo'}', serverStores: raw['file_bytes']!),
                      (label: 'Category', youSee: doc.category, serverStores: raw['category']!),
                      (
                        label: 'Expiry date (kept readable for reminders)',
                        youSee: raw['expiry_date']!,
                        serverStores: raw['expiry_date']!,
                      ),
                    ];
                  }),
                  icon: const Icon(Icons.dns_outlined, color: AnchorColors.primaryNavy),
                  label: Text('See what the server stores', style: AnchorTypography.bodyMedium),
                ),
              ),
              if (GroupService().canEditSpace(doc.familyId))
                Center(
                  child: TextButton.icon(
                    icon: const Icon(Icons.edit_outlined, color: AnchorColors.primaryNavy),
                    label: Text('Edit Document', style: AnchorTypography.bodyMedium),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showDocumentForm(fromScan: false, existing: doc);
                    },
                  ),
                ),
              Center(
                child: TextButton.icon(
                  icon: const Icon(Icons.delete_outline, color: AnchorColors.alertCoral),
                  label: Text('Delete Document', style: AnchorTypography.bodyMedium.copyWith(color: AnchorColors.alertCoral)),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _confirmDelete(doc);
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<Uint8List?> _decrypt(DocumentItem doc) async {
    setState(() => _isDecrypting = true);
    try {
      return await _repo.downloadDocumentFile(doc);
    } catch (e) {
      debugPrint('Decrypt file notice: $e');
      _showScanError("Couldn't download or decrypt this file.");
      return null;
    } finally {
      if (mounted) setState(() => _isDecrypting = false);
    }
  }

  Future<void> _openFile(DocumentItem doc) async {
    final bytes = await _decrypt(doc);
    if (bytes == null || !mounted) return;
    if ((doc.mimeType ?? '').startsWith('image/')) {
      Navigator.push(context, MaterialPageRoute(builder: (_) => _DecryptedImageViewer(title: doc.title, bytes: bytes)));
    } else {
      await _shareBytes(doc, bytes);
    }
  }

  Future<void> _shareFile(DocumentItem doc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Share a decrypted copy?', style: AnchorTypography.headlineMedium),
        content: Text(
          'The file will leave your encrypted vault. Whoever receives it can read it.',
          style: AnchorTypography.bodySmall,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: Text('Share', style: AnchorTypography.buttonText)),
        ],
      ),
    );
    if (ok != true) return;
    final bytes = await _decrypt(doc);
    if (bytes != null) await _shareBytes(doc, bytes);
  }

  /// Writes the decrypted file to a temp file only for the share sheet, then deletes it.
  Future<void> _shareBytes(DocumentItem doc, Uint8List bytes) async {
    final ext = switch (doc.mimeType) { 'application/pdf' => 'pdf', 'image/png' => 'png', _ => 'jpg' };
    final safeName = doc.title.replaceAll(RegExp(r'[^A-Za-z0-9 _-]'), '').trim();
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/${safeName.isEmpty ? 'document' : safeName}.$ext');
    await file.writeAsBytes(bytes, flush: true);
    try {
      await Share.shareXFiles([XFile(file.path, mimeType: doc.mimeType)]);
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  Future<void> _confirmDelete(DocumentItem doc) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AnchorColors.cardCreamElevated,
        title: Text('Delete "${doc.title}"?', style: AnchorTypography.headlineMedium),
        content: Text('The details and the encrypted file are removed permanently.', style: AnchorTypography.bodySmall),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text('Cancel', style: AnchorTypography.bodyMedium)),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: AnchorColors.alertCoral, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text('Delete', style: AnchorTypography.buttonText),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _repo.deleteDocument(doc);
    } catch (e) {
      debugPrint('Delete document notice: $e');
      _showScanError("Couldn't delete this document. Please try again.");
    }
  }

  Widget _buildDetailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: AnchorColors.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.textMuted)),
                const SizedBox(height: 2),
                Text(value, style: AnchorTypography.bodyLarge),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static String _formatDate(DateTime d) {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${d.day} ${months[d.month - 1]} ${d.year}';
  }

  IconData _iconFor(String category) {
    switch (category) {
      case 'Identity':
        return Icons.badge_outlined;
      case 'Financial & Legal':
        return Icons.account_balance_outlined;
      case 'Education':
        return Icons.school_outlined;
      case 'Medical':
        return Icons.medical_services_outlined;
      case 'Household':
        return Icons.home_work_outlined;
      default:
        return Icons.description_outlined;
    }
  }

  Widget _buildBody(List<DocumentItem> filtered) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator(color: AnchorColors.primaryNavy));
    }
    if (_loadError != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 54, color: AnchorColors.textMuted),
            const SizedBox(height: 12),
            Text(_loadError!, style: AnchorTypography.titleMedium),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _loadDocuments, child: Text('Retry', style: AnchorTypography.buttonText)),
          ],
        ),
      );
    }
    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.folder_open_outlined, size: 54, color: AnchorColors.textMuted),
            const SizedBox(height: 12),
            Text('No documents in $_selectedCategory', style: AnchorTypography.titleMedium),
            const SizedBox(height: 6),
            Text('Tap + or Scan to add your first document', style: AnchorTypography.bodySmall),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadDocuments,
      child: ListView.separated(
        padding: const EdgeInsets.all(16.0),
        itemCount: filtered.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (context, index) {
          final doc = filtered[index];
          final details = [
            if (doc.idNumber.isNotEmpty) 'ID: ${doc.idNumber}',
            'Expiry: ${doc.expiryDate != null ? _formatDate(doc.expiryDate!) : 'N/A'}',
          ].join(' • ');
          return InkWell(
            onTap: () => _showDocumentDetails(doc),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AnchorColors.cardCreamElevated,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: AnchorColors.borderSand),
                boxShadow: [
                  BoxShadow(color: AnchorColors.primaryNavy.withOpacity(0.02), blurRadius: 6, offset: const Offset(0, 2)),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AnchorColors.creamBox,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(_iconFor(doc.category), color: AnchorColors.primaryNavy, size: 24),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(child: Text(doc.title, style: AnchorTypography.titleSmall)),
                            if (doc.hasFile) ...[
                              const SizedBox(width: 6),
                              const Icon(Icons.attach_file, size: 14, color: AnchorColors.textMuted),
                            ],
                          ],
                        ),
                        if (doc.holderName.isNotEmpty) Text(doc.holderName, style: AnchorTypography.bodySmall),
                        const SizedBox(height: 2),
                        Text(details, style: AnchorTypography.bodySmall),
                      ],
                    ),
                  ),
                  if (doc.isExpiringSoon || doc.isExpired)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: AnchorColors.alertCoral.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        doc.isExpired ? 'Expired' : 'Alert',
                        style: AnchorTypography.bodySmall.copyWith(color: AnchorColors.alertCoral, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _selectedCategory == 'All'
        ? _documents
        : _documents.where((d) => d.category == _selectedCategory).toList();

    return Scaffold(
      backgroundColor: AnchorColors.bgWarmCream,
      appBar: AppBar(
        title: Text('Document Vault', style: AnchorTypography.headlineLarge),
        actions: [
          IconButton(
            icon: const Icon(Icons.add_a_photo_outlined, color: AnchorColors.primaryNavy),
            onPressed: () => _triggerAiOcrScan(ImageSource.camera),
          ),
          IconButton(
            icon: const Icon(Icons.add, color: AnchorColors.primaryNavy),
            onPressed: _showAddDocumentSheet,
          ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              // Category Selector Filter Bar
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
                child: Row(
                  children: _categories.map((cat) {
                    final isSelected = _selectedCategory == cat;
                    return Padding(
                      padding: const EdgeInsets.only(right: 8.0),
                      child: ChoiceChip(
                        label: Text(cat, style: AnchorTypography.bodySmall.copyWith(
                          color: isSelected ? AnchorColors.onPrimary : AnchorColors.primaryNavy,
                          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                        )),
                        selected: isSelected,
                        selectedColor: AnchorColors.primaryNavy,
                        backgroundColor: AnchorColors.creamBox,
                        side: BorderSide(color: isSelected ? AnchorColors.primaryNavy : AnchorColors.borderSand),
                        onSelected: (val) => setState(() => _selectedCategory = cat),
                      ),
                    );
                  }).toList(),
                ),
              ),

              // Document List
              Expanded(child: _buildBody(filtered)),
            ],
          ),

          if (_isDecrypting)
            Container(
              color: Colors.black.withOpacity(0.4),
              child: const Center(child: CircularProgressIndicator(color: Colors.white)),
            ),

          // Fullscreen AI Processing Loading Overlay
          if (_isAnalyzing)
            Container(
              color: Colors.black.withOpacity(0.65),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.all(28),
                  decoration: BoxDecoration(
                    color: AnchorColors.cardCreamElevated,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: AnchorColors.borderSand),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(color: AnchorColors.primaryNavy),
                      const SizedBox(height: 20),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.auto_awesome, color: AnchorColors.statusMint),
                          const SizedBox(width: 8),
                          Text(_scanOnDevice ? 'Reading document on this iPhone...' : 'Analyzing document with Gemini AI...',
                              style: AnchorTypography.titleSmall),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text('Extracting names, numbers & expiry dates...', style: AnchorTypography.bodySmall),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null, // both live in the Vault tab at once
        backgroundColor: AnchorColors.primaryNavy,
        onPressed: () => _triggerAiOcrScan(ImageSource.camera),
        icon: const Icon(Icons.center_focus_strong, color: AnchorColors.onPrimary),
        label: Text('AI OCR Scan', style: AnchorTypography.buttonText),
      ),
    );
  }
}

class _PickedFile {
  final Uint8List bytes;
  final String mimeType;
  const _PickedFile(this.bytes, this.mimeType);
}

/// Shows a decrypted image from memory only; nothing is written to disk.
class _DecryptedImageViewer extends StatelessWidget {
  final String title;
  final Uint8List bytes;
  const _DecryptedImageViewer({required this.title, required this.bytes});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(title, style: AnchorTypography.titleMedium.copyWith(color: Colors.white)),
      ),
      body: Center(
        child: InteractiveViewer(maxScale: 5, child: Image.memory(bytes)),
      ),
    );
  }
}
