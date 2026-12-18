// 책 옆면은 책마다(2026-11-23 사용자 '가호를 눌러 연 화면이니까 여기서 고른 모양은 가호에만'):
// 고른 책만 바뀌고, 따로 고르지 않은 책은 옛 '모든 책' 값(기본값)을 그대로 쓴다
import 'package:chaekjang/domain/types.dart';
import 'package:chaekjang/scene_config/spine_look.dart';
import 'package:chaekjang/ui/cover_photo.dart' show spinePhotoCovers;
import 'package:flutter_test/flutter_test.dart';

import 'all_books_select_toast_test.dart' show fakeDb;

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    fakeDb();
  });
  tearDown(() => spineLooks.setForTest(const {}));

  test('고른 책만 그 모양, 나머지는 기본값(옛 모든 책 값)', () {
    spineLooks.setForTest({'gaho': SpineLook.photo}, base: SpineLook.stripe);
    expect(spineLooks.of('gaho'), SpineLook.photo);
    expect(spineLooks.of('other'), SpineLook.stripe);
  });

  test('한 책을 바꾸면 그 책만 바뀌고, 다시 그리라는 알림과 열쇠가 바뀐다', () async {
    spineLooks.setForTest({'gaho': SpineLook.photo});
    final key0 = spineLooks.key;
    var told = 0;
    void listen() => told++;
    spineLooks.addListener(listen);
    addTearDown(() => spineLooks.removeListener(listen));
    await spineLooks.set('other', SpineLook.stripe);
    expect(spineLooks.of('other'), SpineLook.stripe);
    expect(spineLooks.of('gaho'), SpineLook.photo);
    expect(spineLooks.of('third'), SpineLook.color);
    expect(told, 1);
    expect(spineLooks.key, isNot(key0));
  });

  // 2026-12-18 사용자 '실물로 하다가 앱 나갔다 오니까 실물 빠져': 책장을 처음 그릴 때 책등 사진을 받을 표지를
  // 아직 비어 있던 책장 목록으로 골라 모두 단색으로 받았다. 받을 책 목록에서 바로 고른다
  test('책등 사진을 받을 표지는 넘겨받은 책 가운데 실물을 고른 책의 표지(같은 표지를 쓰는 책 하나라도 실물이면)', () {
    spineLooks.setForTest({'a': SpineLook.photo, 'c': SpineLook.stripe, 'd': SpineLook.photo});
    final books = [
      Book(id: 'a', title: '가', coverArtUri: 'https://img/a.jpg'),
      Book(id: 'b', title: '나', coverArtUri: 'https://img/b.jpg'),
      Book(id: 'c', title: '다', coverArtUri: 'https://img/c.jpg'),
      Book(id: 'd', title: '라'), // 표지 사진이 없는 책
      Book(id: 'e', title: '마', coverArtUri: 'https://img/a.jpg'),
    ];
    expect(spinePhotoCovers(books), {'https://img/a.jpg'});
    expect(spinePhotoCovers(const []), isEmpty);
    spineLooks.setForTest(const {}, base: SpineLook.photo);
    expect(spinePhotoCovers(books), {'https://img/a.jpg', 'https://img/b.jpg', 'https://img/c.jpg'});
  });
}
