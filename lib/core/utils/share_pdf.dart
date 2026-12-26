import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Abre el menú de compartir con un PDF armado en memoria. En la web no hay carpetas:
/// se comparte (o se descarga) desde la memoria.
Future<void> sharePdf(Uint8List bytes, {required String fileName, String? subject, String? text}) async {
  final XFile file;
  if (kIsWeb) {
    file = XFile.fromData(bytes, name: fileName, mimeType: 'application/pdf');
  } else {
    final saved = File('${(await getTemporaryDirectory()).path}/$fileName');
    await saved.writeAsBytes(bytes, flush: true);
    file = XFile(saved.path, name: fileName, mimeType: 'application/pdf');
  }
  await Share.shareXFiles([file], subject: subject, text: text);
}
