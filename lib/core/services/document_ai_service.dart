import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:intl/intl.dart';
import '../config/app_config.dart';

/// The scan couldn't produce real details. [message] is safe to show the user.
class DocumentAiException implements Exception {
  final String message;
  const DocumentAiException(this.message);

  @override
  String toString() => message;
}

class DocumentAiResult {
  final String title;
  final String category; // 'Identity', 'Financial & Legal', 'Education', 'Medical', 'Household'
  final String documentNumber;
  final String holderName;
  final String? issueDate;
  final String? expiryDate;
  final String summary;
  final List<String> tags;
  final String rawText;
  final bool isExpiringSoon;

  DocumentAiResult({
    required this.title,
    required this.category,
    required this.documentNumber,
    required this.holderName,
    this.issueDate,
    this.expiryDate,
    required this.summary,
    required this.tags,
    required this.rawText,
    this.isExpiringSoon = false,
  });

  factory DocumentAiResult.fromJson(Map<String, dynamic> json, String rawText) {
    return DocumentAiResult(
      title: json['title'] as String? ?? 'Scanned Vault Document',
      category: json['category'] as String? ?? 'Financial & Legal',
      documentNumber: json['documentNumber'] as String? ?? '',
      holderName: json['holderName'] as String? ?? '',
      issueDate: json['issueDate'] as String?,
      expiryDate: json['expiryDate'] as String?,
      summary: json['summary'] as String? ?? 'Scanned and encrypted into Anchor Vault.',
      tags: (json['tags'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? ['Scanned', 'Vault'],
      rawText: rawText,
      isExpiringSoon: json['isExpiringSoon'] as bool? ?? false,
    );
  }
}

/// Reads a date typed by the user or returned by Gemini ("20 Nov 2026"), or
/// returns null if it can't be understood.
DateTime? parseDocumentDate(String input) {
  final text = input.trim();
  final iso = DateTime.tryParse(text);
  if (iso != null) return iso;
  for (final pattern in const ['d MMM yyyy', 'd MMMM yyyy', 'd/M/yyyy', 'd-M-yyyy']) {
    try {
      return DateFormat(pattern, 'en_US').parseStrict(text);
    } on FormatException {
      continue;
    }
  }
  return null;
}

class DocumentAiService {
  // Per model: a busy model can stall for a minute, so move on to the next one.
  static const Duration _scanTimeout = Duration(seconds: 20);

  static String _mimeTypeFor(String? path) {
    final lower = path?.toLowerCase() ?? '';
    if (lower.endsWith('.pdf')) return 'application/pdf';
    if (lower.endsWith('.png')) return 'image/png';
    return 'image/jpeg';
  }

  DocumentAiService._();
  static final DocumentAiService instance = DocumentAiService._();

  /// Process an image file or bytes through Gemini Vision AI OCR & Metadata extraction
  Future<DocumentAiResult> analyzeDocument({
    String? imagePath,
    Uint8List? imageBytes,
    String? mimeType,
  }) async {
    Uint8List? bytes = imageBytes;
    if (bytes == null && imagePath != null) {
      final file = File(imagePath);
      if (await file.exists()) {
        bytes = await file.readAsBytes();
      }
    }

    if (bytes == null || bytes.isEmpty) {
      throw const DocumentAiException("Couldn't read that file. Please try another one.");
    }

    final apiKey = AppConfig.geminiApiKey;
    if (apiKey.isEmpty) {
      throw const DocumentAiException('Document scanning is not set up yet.');
    }

    final candidateModels = [
      'gemini-2.5-flash',
      'gemini-3.5-flash',
      'gemini-3.8-flash',
    ];

    const prompt = '''
You are an expert Document Scanner & OCR Classifier for Anchor, a family digital vault app.
Analyze this document image carefully and extract all relevant structured metadata.

Return ONLY a valid JSON object matching the following structure (no markdown formatting, no code blocks):
{
  "title": "<Concise, clear title e.g. HDFC Life Insurance Policy, Passport (Jane Doe), Vehicle RC>",
  "category": "<Must be one of: 'Identity', 'Financial & Legal', 'Education', 'Medical', 'Household'>",
  "documentNumber": "<Extracted ID number, passport number, policy number, or registration number>",
  "holderName": "<Full name of the person named on the document>",
  "issueDate": "<Date of issue formatted as DD MMM YYYY if present, or null>",
  "expiryDate": "<Date of expiry formatted as DD MMM YYYY if present, or null>",
  "summary": "<1-2 sentence description of what this document covers>",
  "tags": ["<Tag1>", "<Tag2>", "<Tag3>"],
  "isExpiringSoon": <true if expiry date is within 60 days from today, else false>
}
''';

    final content = [
      Content.multi([
        TextPart(prompt),
        DataPart(mimeType ?? _mimeTypeFor(imagePath), bytes),
      ])
    ];

    for (final modelName in candidateModels) {
      try {
        final model = GenerativeModel(
          model: modelName,
          apiKey: apiKey,
        );

        final response = await model.generateContent(content).timeout(_scanTimeout);
        final text = response.text?.trim() ?? '';
        if (text.isEmpty) continue;

        // Clean JSON output string
        String cleanJson = text;
        if (cleanJson.startsWith('```json')) {
          cleanJson = cleanJson.replaceAll(RegExp(r'^```json\s*'), '').replaceAll(RegExp(r'\s*```$'), '');
        } else if (cleanJson.startsWith('```')) {
          cleanJson = cleanJson.replaceAll(RegExp(r'^```\s*'), '').replaceAll(RegExp(r'\s*```$'), '');
        }

        final Map<String, dynamic> parsedJson = jsonDecode(cleanJson);
        debugPrint('[DocumentAiService] Successfully analyzed with $modelName');
        return DocumentAiResult.fromJson(parsedJson, text);
      } catch (e) {
        debugPrint('[DocumentAiService] Model $modelName failed: $e. Trying next model...');
      }
    }

    throw const DocumentAiException("Couldn't read this document. Check your connection or enter the details yourself.");
  }
}
