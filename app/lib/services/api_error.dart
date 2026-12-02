/// 서버가 돌려준 오류(상태 · 코드 · 한국어 메시지). 화면에 보일 문장은 error_text.dart errorText
class ApiError implements Exception {
  ApiError(this.status, this.code, this.message, {this.files = const []});
  final int status;
  final String code, message;

  /// 'missing_files': 서버에 없어 다시 올려야 하는 사진 id(서버가 지운 기록의 사진을 정리한 뒤 다른 기기가 그 기록을 되살렸을 때)
  final List<String> files;

  @override
  String toString() => message;
}
