import 'dart:js_interop';
import 'dart:typed_data';
import 'package:web/web.dart' as web;

/// Saves raw bytes as an automatic browser file download on Web / PWA.
Future<String> saveBytesToBrowserDownload(String fileName, List<int> bytes) async {
  final data = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  final blobParts = <web.BlobPart>[data.toJS].toJS;
  final blob = web.Blob(
    blobParts,
    web.BlobPropertyBag(type: 'application/octet-stream'),
  );
  final objectUrl = web.URL.createObjectURL(blob);

  final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
  anchor.href = objectUrl;
  anchor.download = fileName;
  anchor.style.display = 'none';
  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();

  Future.delayed(const Duration(seconds: 5), () {
    try {
      web.URL.revokeObjectURL(objectUrl);
    } catch (_) {}
  });

  return 'Browser Downloads ($fileName)';
}

/// Fetches a remote relay file attachment in-browser and saves it with its filename.
Future<String> downloadUrlToBrowser(String url, String fileName) async {
  try {
    final response = await web.window.fetch(url.toJS).toDart;
    if (response.ok) {
      final buffer = await response.arrayBuffer().toDart;
      final bytes = buffer.toDart.asUint8List();
      return await saveBytesToBrowserDownload(fileName, bytes);
    }
  } catch (_) {}

  // Fallback direct anchor download
  final anchor = web.document.createElement('a') as web.HTMLAnchorElement;
  anchor.href = url;
  anchor.download = fileName;
  anchor.target = '_blank';
  anchor.rel = 'noopener noreferrer';
  anchor.style.display = 'none';
  web.document.body?.append(anchor);
  anchor.click();
  anchor.remove();
  return 'Browser Downloads ($fileName)';
}
