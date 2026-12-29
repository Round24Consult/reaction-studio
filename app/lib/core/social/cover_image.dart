import 'dart:io';
import 'dart:typed_data';

// A cover is optional. Never follow links or substitute a path from metadata.
Future<Uint8List?> readCoverJpeg(String path) async {
  const limit = 2000000;
  if (await FileSystemEntity.type(path, followLinks: false) != FileSystemEntityType.file) {
    return null;
  }
  final file = File(path);
  if (await file.length() > limit) return null;
  final bytes = await file.readAsBytes();
  if (bytes.length < 4 ||
      bytes.length > limit ||
      bytes[0] != 0xff ||
      bytes[1] != 0xd8 ||
      bytes[2] != 0xff ||
      bytes[bytes.length - 2] != 0xff ||
      bytes.last != 0xd9) {
    return null;
  }
  return bytes;
}
