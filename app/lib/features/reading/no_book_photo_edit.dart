// '책 없이 읽기' 그림 넣기(2026-12-16 사용자 '책 없이 읽기에서 왼쪽 이미지 누르면 사용자가 이미지 넣을 수 있게 해줘'):
// 아직 없으면 바로 사진 고르기, 있으면 시트 '이미지 바꾸기 · 이미지 삭제'(표지 고치기 시트와 같은 모양)
library;

import 'package:flutter/material.dart';

import '../../services/photos.dart';
import '../../store/no_book_photo.dart';
import '../../ui/alert.dart';
import '../../ui/feedback.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';

/// 화면 읽기 이름
String get noBookPhotoLabel => NoBookPhoto.instance.file == null ? '${NoBookCover.name} 이미지 넣기' : '${NoBookCover.name} 이미지 바꾸기 · 삭제';

Future<void> _pick(BuildContext context) async {
  final r = await pickPhoto('library');
  if (!context.mounted) return;
  switch (r) {
    case PhotoOk(:final uri):
      try {
        await NoBookPhoto.instance.put(uri);
      } catch (e) {
        if (context.mounted) appAlert(context, '이미지를 넣지 못했어요', errorText(e));
      }
    case PhotoFail(reason: 'denied'):
      showToast(context, deniedMessage('library'));
    case PhotoFail(reason: 'error'):
      appAlert(context, '사진을 불러오지 못했어요', '다른 사진으로 다시 시도해 주세요.');
    case PhotoFail():
      break;
  }
}

Future<void> editNoBookPhoto(BuildContext context) async {
  if (NoBookPhoto.instance.file == null) return _pick(context);
  await showSheet<void>(
    context,
    builder: (ctx) => ListGroup(children: [
      ListItem(
        label: '이미지 바꾸기',
        icon: const LucideIcon('Image', color: AppColors.icon),
        onPress: () {
          Navigator.pop(ctx);
          _pick(context);
        },
      ),
      ListItem(
        label: '이미지 삭제',
        danger: true,
        icon: const LucideIcon('Trash2', color: AppColors.danger),
        onPress: () {
          Navigator.pop(ctx);
          NoBookPhoto.instance.remove();
        },
      ),
    ]),
  );
}

/// 누르면 그림을 넣는 '책 없이 읽기' 표지. 오른쪽 아래 흰 원으로 누를 수 있음을 보인다: 비었으면 +, 넣은 뒤에는 큰 카드에만 연필(목록 줄은 그림만)
class NoBookPhotoTile extends StatelessWidget {
  const NoBookPhotoTile({super.key, required this.width});
  final double width;

  bool get _large => width > CoverSize.row;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: NoBookPhoto.instance,
        builder: (context, _) => Semantics(
          container: true,
          button: true,
          label: noBookPhotoLabel,
          onTap: () => editNoBookPhoto(context),
          excludeSemantics: true,
          child: Pressable(
            onPress: () => editNoBookPhoto(context),
            child: Stack(clipBehavior: Clip.none, children: [
              NoBookCover(width: width),
              if (_large || NoBookPhoto.instance.file == null)
                Positioned(
                  right: -Space.xs,
                  bottom: -Space.xs,
                  child: Container(
                    width: _large ? ControlSize.radio : IconSize.small,
                    height: _large ? ControlSize.radio : IconSize.small,
                    decoration: const BoxDecoration(color: AppColors.white, shape: BoxShape.circle, boxShadow: [Shape.floatShadow]),
                    child: Center(child: LucideIcon(NoBookPhoto.instance.file == null ? 'Plus' : 'Pencil', size: IconSize.small * (_large ? 0.8 : 0.6), color: AppColors.inkSoft)),
                  ),
                ),
            ]),
          ),
        ),
      );
}
