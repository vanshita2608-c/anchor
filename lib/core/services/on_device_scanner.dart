import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';

import 'document_ai_service.dart';

/// Scans documents on the device: Apple's Vision framework reads the text
/// (ios/Runner/AppDelegate.swift) and [DocumentFieldParser] picks out the
/// fields. The image never leaves the phone.
class OnDeviceScanner {
  OnDeviceScanner._();
  static final OnDeviceScanner instance = OnDeviceScanner._();

  static const _channel = MethodChannel('anchor/vision_ocr');
  static const _storage = FlutterSecureStorage();
  static const _prefKey = 'anchor_scan_on_device';

  bool get isSupported => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// On-device scanning is the default wherever it's supported.
  Future<bool> isPreferred() async => isSupported && (await _storage.read(key: _prefKey)) != 'false';

  Future<void> setPreferred(bool onDevice) => _storage.write(key: _prefKey, value: onDevice ? 'true' : 'false');

  Future<DocumentAiResult> scan(String path) async {
    final List<String> lines;
    try {
      lines = (await _channel.invokeListMethod<String>('recognizeText', {'path': path})) ?? const [];
    } on PlatformException catch (e) {
      throw DocumentAiException("Couldn't read this document on the device (${e.message}).");
    }
    if (lines.isEmpty) {
      throw const DocumentAiException('No text was found. Try a sharper photo with good light, or enter the details yourself.');
    }
    return DocumentFieldParser.parse(lines);
  }
}

/// Turns recognised text lines into document fields with rules for common
/// Indian and international documents. Pure Dart, so it's unit-tested.
class DocumentFieldParser {
  DocumentFieldParser._();

  static const _types = <(String title, String category, List<String> keywords)>[
    ('Passport', 'Identity', ['passport', 'republic of india', 'type/type']),
    ('Aadhaar Card', 'Identity', ['aadhaar', 'unique identification', 'uidai']),
    ('PAN Card', 'Identity', ['permanent account number', 'income tax department']),
    ('Driving Licence', 'Identity', ['driving licence', 'driving license', 'transport department']),
    ('Voter ID', 'Identity', ['election commission', 'elector']),
    ('Insurance Policy', 'Financial & Legal', ['insurance', 'policy no', 'policy number', 'premium', 'sum insured']),
    ('Property Document', 'Financial & Legal', ['sale deed', 'property', 'registration act', 'conveyance']),
    ('Bank Document', 'Financial & Legal', ['bank', 'account statement', 'ifsc', 'loan']),
    ('Vehicle Registration', 'Household', ['registration certificate', 'chassis', 'engine no', 'vehicle']),
    ('Utility Bill', 'Household', ['electricity', 'water bill', 'gas', 'broadband', 'consumer no', 'bill date']),
    ('Warranty Card', 'Household', ['warranty', 'guarantee']),
    ('Medical Record', 'Medical', ['hospital', 'prescription', 'diagnosis', 'patient', 'clinic', 'health']),
    ('Certificate', 'Education', ['university', 'certificate', 'marksheet', 'grade card', 'degree', 'board of']),
  ];

  static final _numberPatterns = <RegExp>[
    RegExp(r'\b[A-Z][0-9]{7}\b'), // passport
    RegExp(r'\b[A-Z]{5}[0-9]{4}[A-Z]\b'), // PAN
    RegExp(r'\b[2-9][0-9]{3}\s?[0-9]{4}\s?[0-9]{4}\b'), // Aadhaar
    RegExp(r'\b[A-Z]{2}[- ]?[0-9]{2}[- ]?[0-9]{4}[- ]?[0-9]{7}\b'), // driving licence
    RegExp(r'\b[A-Z]{3}[0-9]{7}\b'), // voter ID
  ];

  static final _labelledNumber =
      RegExp(r'(?:policy|licen[cs]e|certificate|account|consumer|registration|document|card|id)\s*(?:no\.?|number|#)\s*[:.\-]?\s*([A-Z0-9/\-]{5,})', caseSensitive: false);

  static final _expiryWords = RegExp(r'expir|valid\s*(till|upto|up to|until|thru|through)|validity|renewal due|due date|date of expiry', caseSensitive: false);
  static final _issueWords = RegExp(r'issue|birth|dob|d\.o\.b', caseSensitive: false);

  static DocumentAiResult parse(List<String> lines) {
    final text = lines.join('\n');
    final lower = text.toLowerCase();

    var title = 'Scanned Document';
    var category = 'Financial & Legal';
    for (final (t, c, keywords) in _types) {
      if (keywords.any(lower.contains)) {
        title = t;
        category = c;
        break;
      }
    }

    final number = _findNumber(lines);
    final holder = _findName(lines);
    final expiry = _findExpiry(lines);
    final issue = _findIssue(lines);

    return DocumentAiResult(
      title: holder.isNotEmpty && category == 'Identity' ? '$title ($holder)' : title,
      category: category,
      documentNumber: number,
      holderName: holder,
      issueDate: issue == null ? null : _fmt(issue),
      expiryDate: expiry == null ? null : _fmt(expiry),
      summary: 'Read on this device. ${lines.length} lines of text recognised; nothing was uploaded.',
      tags: ['On-device', category.split(' ').first],
      rawText: text,
      isExpiringSoon: expiry != null && expiry.difference(DateTime.now()).inDays.between(0, 60),
    );
  }

  /// The due / expiry date mentioned in some text, if any (used for emails too).
  static DateTime? dueDateIn(List<String> lines) => _findExpiry(lines);

  /// Guesses (title, category) from text, e.g. ('Insurance Policy', 'Financial & Legal').
  static (String, String)? typeOf(String text) {
    final lower = text.toLowerCase();
    for (final (t, c, keywords) in _types) {
      if (keywords.any(lower.contains)) return (t, c);
    }
    return null;
  }

  static String _fmt(DateTime d) => DateFormat('d MMM yyyy', 'en_US').format(d);

  static String _findNumber(List<String> lines) {
    for (final line in lines) {
      final m = _labelledNumber.firstMatch(line);
      if (m != null) return m.group(1)!.trim();
    }
    for (final pattern in _numberPatterns) {
      for (final line in lines) {
        final m = pattern.firstMatch(line.toUpperCase());
        if (m != null) return m.group(0)!.trim();
      }
    }
    return '';
  }

  static String _findName(List<String> lines) {
    String clean(String s) => s.replaceAll(RegExp(r'[^A-Za-z .]'), '').trim();
    bool plausible(String s) => s.length >= 3 && s.split(' ').length <= 5 && !RegExp(r'\d').hasMatch(s);

    String? surname, given;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final l = line.toLowerCase();
      final inline = RegExp(r'^\s*(?:name|holder|insured|patient|policy ?holder)\s*[:\-]\s*(.+)$', caseSensitive: false).firstMatch(line);
      if (inline != null && plausible(clean(inline.group(1)!))) return _title(clean(inline.group(1)!));
      final next = i + 1 < lines.length ? clean(lines[i + 1]) : '';
      if (l.contains('surname')) surname = plausible(next) ? next : surname;
      if (l.contains('given name')) given = plausible(next) ? next : given;
      if (RegExp(r'^\s*name\s*$', caseSensitive: false).hasMatch(line) && plausible(next)) return _title(next);
    }
    if (given != null || surname != null) return _title([given, surname].whereType<String>().join(' '));
    return '';
  }

  static String _title(String s) =>
      s.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase()).join(' ');

  static DateTime? _findExpiry(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      if (!_expiryWords.hasMatch(lines[i])) continue;
      final here = _datesIn(lines[i]);
      if (here.isNotEmpty) return here.last;
      if (i + 1 < lines.length) {
        final next = _datesIn(lines[i + 1]);
        if (next.isNotEmpty) return next.last;
      }
    }
    // No label: the latest future date that isn't next to "issue"/"birth".
    final candidates = <DateTime>[
      for (final line in lines)
        if (!_issueWords.hasMatch(line)) ..._datesIn(line),
    ]..removeWhere((d) => d.isBefore(DateTime.now()));
    if (candidates.isEmpty) return null;
    candidates.sort();
    return candidates.last;
  }

  static DateTime? _findIssue(List<String> lines) {
    for (var i = 0; i < lines.length; i++) {
      if (!RegExp(r'issue', caseSensitive: false).hasMatch(lines[i])) continue;
      final here = _datesIn(lines[i]);
      if (here.isNotEmpty) return here.first;
      if (i + 1 < lines.length && _datesIn(lines[i + 1]).isNotEmpty) return _datesIn(lines[i + 1]).first;
    }
    return null;
  }

  static const _months = {
    'jan': 1, 'feb': 2, 'mar': 3, 'apr': 4, 'may': 5, 'jun': 6,
    'jul': 7, 'aug': 8, 'sep': 9, 'oct': 10, 'nov': 11, 'dec': 12,
  };

  /// Dates written as 14/02/2027, 14-02-2027, 14.02.2027, 14 FEB 2027,
  /// 14 Feb/Fév 2027 (passports), or 2027-02-14.
  static List<DateTime> _datesIn(String line) {
    final found = <DateTime>[];
    for (final m in RegExp(r'\b(\d{1,2})[/\-.](\d{1,2})[/\-.](\d{4})\b').allMatches(line)) {
      final d = _safeDate(int.parse(m.group(3)!), int.parse(m.group(2)!), int.parse(m.group(1)!));
      if (d != null) found.add(d);
    }
    for (final m in RegExp(r'\b(\d{4})-(\d{2})-(\d{2})\b').allMatches(line)) {
      final d = _safeDate(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
      if (d != null) found.add(d);
    }
    for (final m in RegExp(r'\b(\d{1,2})\s+([A-Za-z]{3})[A-Za-zé/ ]*?\s+(\d{4})\b').allMatches(line)) {
      final month = _months[m.group(2)!.toLowerCase()];
      if (month == null) continue;
      final d = _safeDate(int.parse(m.group(3)!), month, int.parse(m.group(1)!));
      if (d != null) found.add(d);
    }
    return found;
  }

  static DateTime? _safeDate(int y, int m, int d) {
    if (y < 1900 || y > 2200 || m < 1 || m > 12 || d < 1 || d > 31) return null;
    final date = DateTime(y, m, d);
    return date.month == m ? date : null; // rejects 31/02
  }
}

extension on int {
  bool between(int lo, int hi) => this >= lo && this <= hi;
}
