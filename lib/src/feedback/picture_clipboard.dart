import 'dart:typed_data';

/// The device's clipboard, for the pictures Flutter's own cannot read.
abstract interface class const PictureClipboard() {
  /// Whether [readPicture] can show the picture before the user asks for it:
  /// false where the system asks their permission to read it.
  bool get readsWithoutAsking;

  /// Tells one copy from the next, without reading what was copied. Null when
  /// that is no picture.
  Future<int?> pictureCopy();

  /// The picture as a file Flutter reads. Null when there is none, or the user
  /// did not allow it.
  Future<Uint8List?> readPicture();
}
