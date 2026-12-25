import 'dart:convert';
import 'dart:io';

import 'package:core/core.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../web_download_helper.dart';

/// Generates downloadable/printable Recovery Key kits (plain-text `.txt` and
/// printable QR-code `.pdf`) for zero-knowledge E2EE onboarding.
class RecoveryKitExportService {
  const RecoveryKitExportService._();

  /// Builds a human-readable plain-text Recovery Key backup file.
  static String buildPlainTextRecoveryKit({
    required String formattedRecoveryKey,
    String? accountEmail,
    DateTime? generatedAt,
  }) {
    final timestamp = (generatedAt ?? DateTime.now().toUtc()).dateKey;
    final buffer = StringBuffer()
      ..writeln('============================================================')
      ..writeln('                 PETALCOUNT RECOVERY KEY KIT                ')
      ..writeln('============================================================')
      ..writeln()
      ..writeln('Created: $timestamp');
    if (accountEmail != null && accountEmail.trim().isNotEmpty) {
      buffer.writeln('Account: ${accountEmail.trim()}');
    }
    buffer
      ..writeln()
      ..writeln('RECOVERY KEY:')
      ..writeln(formattedRecoveryKey)
      ..writeln()
      ..writeln('IMPORTANT:')
      ..writeln('- Store this key in a password manager or printed safe place.')
      ..writeln('- PetalCount uses zero-knowledge end-to-end encryption.')
      ..writeln(
        '- If you lose both your Passkey and this Recovery Key, your '
        'encrypted data cannot be recovered by anyone.',
      )
      ..writeln('- Never share this key with anyone.');
    return buffer.toString();
  }

  /// Generates a 1-page printable PDF containing the formatted Recovery Key
  /// and a scannable QR code.
  static Future<Uint8List> generateRecoveryKitPdfBytes({
    required String formattedRecoveryKey,
    String? accountEmail,
    DateTime? generatedAt,
  }) async {
    final timestamp = (generatedAt ?? DateTime.now().toUtc()).dateKey;
    final pdf = pw.Document();

    pdf.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.letter,
        margin: const pw.EdgeInsets.all(40),
        build: (context) {
          return pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'PetalCount Recovery Key Kit',
                style: pw.TextStyle(
                  fontSize: 22,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.pink900,
                ),
              ),
              pw.SizedBox(height: 6),
              pw.Text(
                'Created: $timestamp'
                '${accountEmail != null && accountEmail.trim().isNotEmpty ? '   |   Account: ${accountEmail.trim()}' : ''}',
                style: const pw.TextStyle(
                  fontSize: 10,
                  color: PdfColors.grey700,
                ),
              ),
              pw.SizedBox(height: 20),
              pw.Container(
                padding: const pw.EdgeInsets.all(14),
                decoration: pw.BoxDecoration(
                  color: PdfColors.pink50,
                  border: pw.Border.all(color: PdfColors.pink300),
                  borderRadius: pw.BorderRadius.circular(8),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      'Keep This Document Private & Safe',
                      style: pw.TextStyle(
                        fontSize: 12,
                        fontWeight: pw.FontWeight.bold,
                        color: PdfColors.pink900,
                      ),
                    ),
                    pw.SizedBox(height: 6),
                    pw.Text(
                      'PetalCount uses zero-knowledge end-to-end encryption. '
                      'Only you hold the keys to decrypt your fertility charts. '
                      'If you lose access to your Passkey and this Recovery '
                      'Key, your data is permanently unrecoverable.',
                      style: const pw.TextStyle(fontSize: 10),
                    ),
                  ],
                ),
              ),
              pw.SizedBox(height: 24),
              pw.Text(
                'Your 56-Character Recovery Key',
                style: pw.TextStyle(
                  fontSize: 12,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
              pw.SizedBox(height: 10),
              pw.Container(
                width: double.infinity,
                padding: const pw.EdgeInsets.all(16),
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey500),
                  borderRadius: pw.BorderRadius.circular(6),
                ),
                child: pw.Text(
                  formattedRecoveryKey,
                  style: pw.TextStyle(
                    font: pw.Font.courierBold(),
                    fontSize: 13,
                    lineSpacing: 6,
                  ),
                ),
              ),
              pw.SizedBox(height: 28),
              pw.Center(
                child: pw.Column(
                  children: [
                    pw.BarcodeWidget(
                      barcode: pw.Barcode.qrCode(),
                      data: formattedRecoveryKey,
                      width: 170,
                      height: 170,
                    ),
                    pw.SizedBox(height: 8),
                    pw.Text(
                      'Scan or type this key on a new device if Passkey unlock '
                      'is unavailable.',
                      style: const pw.TextStyle(
                        fontSize: 9,
                        color: PdfColors.grey700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );

    return pdf.save();
  }

  /// Downloads (Web) or opens the platform share sheet (Mobile/Desktop) for a
  /// plain-text `.txt` Recovery Key file.
  static Future<void> exportPlainTextKit({
    required String formattedRecoveryKey,
    String? accountEmail,
    DateTime? generatedAt,
  }) async {
    final text = buildPlainTextRecoveryKit(
      formattedRecoveryKey: formattedRecoveryKey,
      accountEmail: accountEmail,
      generatedAt: generatedAt,
    );
    final bytes = Uint8List.fromList(utf8.encode(text));
    const filename = 'PetalCount_Recovery_Key.txt';

    if (kIsWeb) {
      downloadFileWeb(bytes, filename, mimeType: 'text/plain;charset=utf-8');
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$filename');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'text/plain')],
        subject: 'PetalCount Recovery Key',
      ),
    );
  }

  /// Downloads (Web) or opens the platform share/print sheet (Mobile/Desktop)
  /// for a printable PDF Recovery Key kit with QR code.
  static Future<void> exportPdfKit({
    required String formattedRecoveryKey,
    String? accountEmail,
    DateTime? generatedAt,
  }) async {
    final bytes = await generateRecoveryKitPdfBytes(
      formattedRecoveryKey: formattedRecoveryKey,
      accountEmail: accountEmail,
      generatedAt: generatedAt,
    );
    const filename = 'PetalCount_Recovery_Key.pdf';

    if (kIsWeb) {
      downloadFileWeb(bytes, filename, mimeType: 'application/pdf');
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$filename');
    await file.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(file.path, mimeType: 'application/pdf')],
        subject: 'PetalCount Printable Recovery Key',
      ),
    );
  }
}
