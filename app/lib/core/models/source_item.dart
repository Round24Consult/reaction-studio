/// The studio's source id for showing a Mac screen live (it becomes a recorded source when
/// the take is saved).
const String kLiveScreenSourceId = 'screen';

/// Opens the mobile studio without importing a second clip.
const String kCameraSourceId = 'camera';

/// A video you can react to, stored in the app's documents folder.
class SourceItem {
  const SourceItem({
    required this.id,
    required this.title,
    required this.file,
    required this.duration,
    required this.width,
    required this.height,
    required this.fps,
    required this.origin,
    required this.createdAt,
    this.thumbFile,
    this.url,
    this.platform,
    this.kind = 'video',
  });

  final String id;
  final String title;

  /// Path relative to the documents folder (the absolute path changes between installs).
  final String file;
  final String? thumbFile;
  final double duration;
  final int width;
  final int height;
  final double fps;

  /// 'download', 'photos', 'files', 'screen' (a recorded Mac screen) 'lyrics' (a silent scroll) or 'text' (a typed
  /// status, stored as a picture).
  final String origin;
  final String? url;
  final String? platform;
  final DateTime createdAt;

  /// 'video' or 'image'. A photo is shown for the whole take and has no sound.
  final String kind;

  bool get isImage => kind == 'image';

  bool get isPhoneRecording => origin == 'phoneScreen';
  bool get isScreenRecording => origin == 'screen' || isPhoneRecording;

  bool get isLyrics => origin == 'lyrics';

  /// A typed status, stored as a picture.
  bool get isTextStatus => origin == 'text';

  /// What to call it in messages.
  String get kindName => isLyrics ? 'scrolling lyrics' : isTextStatus ? 'status' : (isImage ? 'photo' : 'video');

  double get aspect => (width > 0 && height > 0) ? width / height : 16 / 9;

  Map<String, dynamic> toJson() => {
    'id': id,
    'title': title,
    'file': file,
    'thumbFile': thumbFile,
    'duration': duration,
    'width': width,
    'height': height,
    'fps': fps,
    'origin': origin,
    'url': url,
    'platform': platform,
    'createdAt': createdAt.toIso8601String(),
    'kind': kind,
  };

  factory SourceItem.fromJson(Map<String, dynamic> j) => SourceItem(
    id: j['id'] as String,
    title: j['title'] as String,
    file: j['file'] as String,
    thumbFile: j['thumbFile'] as String?,
    duration: (j['duration'] as num).toDouble(),
    width: (j['width'] as num).toInt(),
    height: (j['height'] as num).toInt(),
    fps: (j['fps'] as num?)?.toDouble() ?? 30,
    origin: j['origin'] as String? ?? 'files',
    url: j['url'] as String?,
    platform: j['platform'] as String?,
    createdAt: DateTime.parse(j['createdAt'] as String),
    kind: j['kind'] as String? ?? 'video',
  );
}
