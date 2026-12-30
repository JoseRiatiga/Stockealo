import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/utils/currency_formatter.dart';
import '../../business/models/business.dart';
import '../../reports/data/catalog_pdf_service.dart';
import '../../reports/data/pdf_type.dart';
import 'cash_week.dart';

/// El resumen de la semana en una hoja, para el dueño o el contador (0.18.28)
Future<({Uint8List bytes, String fileName})> cashWeekPdf({required Business business, required CashWeek week, String? branch}) async {
  final hex = business.color ?? '#1E6B4E';
  final accent = PdfColor.fromHex(RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(hex) ? hex : '#1E6B4E');
  final ink = PdfColor.fromHex('#1F1D18');
  final muted = PdfColor.fromHex('#6E6A60');
  String money(num v) => CurrencyFormatter.formatIn(v, business.currency);
  final doc = pw.Document(
    title: 'Resumen de caja · ${week.label}',
    author: business.name,
    theme: await CatalogPdfService.instance.pdfTheme(),
  );

  pw.Widget row(String label, String value, {bool bold = false}) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 4),
        child: pw.Row(children: [
          pw.Expanded(child: pw.Text(label, style: pw.TextStyle(fontSize: PdfPt.body, color: ink, fontWeight: bold ? pw.FontWeight.bold : null))),
          pw.Text(value, style: pw.TextStyle(fontSize: PdfPt.body, color: ink, fontWeight: bold ? pw.FontWeight.bold : null)),
        ]),
      );
  pw.Widget title(String t) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 18, bottom: 4),
        child: pw.Text(t, style: pw.TextStyle(fontSize: PdfPt.item, fontWeight: pw.FontWeight.bold, color: accent)),
      );

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(36),
    build: (_) => [
      pw.Text(business.name, style: pw.TextStyle(fontSize: PdfPt.title, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.Text(['Resumen de caja', week.label, if (branch != null) branch].join(' · '), style: pw.TextStyle(fontSize: PdfPt.body, color: muted)),
      pw.SizedBox(height: 16),
      pw.Text('Vendiste', style: pw.TextStyle(fontSize: PdfPt.body, color: muted)),
      pw.Text(money(week.sold), style: pw.TextStyle(fontSize: PdfPt.title, fontWeight: pw.FontWeight.bold, color: ink)),
      title('Cómo te pagaron'),
      for (final e in week.byMethod) row(e.key, money(e.value)),
      if (week.debtPayments >= 0.5) row('Incluye abonos de fiados', money(week.debtPayments)),
      title('Movimientos y cierre'),
      row('Entradas', money(week.entries)),
      row('Salidas y gastos', money(week.exits)),
      if (week.staffPaid >= 0.5) row('Pagado a empleados sin efectivo', money(week.staffPaid)),
      row('Mercancía de contado', money(week.purchases)),
      if (week.missing >= 1) row('Faltó al contar', money(week.missing), bold: true),
      if (week.extra >= 1) row('Sobró al contar', money(week.extra), bold: true),
      if (week.missing < 1 && week.extra < 1) row('La caja cuadró', '', bold: true),
      title('Cierres de la semana'),
      for (final s in week.closings)
        row(DateFormat("EEEE d 'de' MMMM", 'es_CO').format(s.openedAt), 'Contado ${money(s.countedAmount ?? 0)}'),
    ],
  ));
  return (bytes: await doc.save(), fileName: 'Resumen_de_caja_${DateFormat('yyyyMMdd').format(week.monday)}.pdf');
}
