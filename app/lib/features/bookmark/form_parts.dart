// 갈피·감상 쓰기 화면이 함께 쓰는 부품(2026-11-19 공통 규칙): 쓰던 글 지킴(갈피 남기기 · 갈피 수정 · 감상 쓰기 · 감상 수정),
// 갈피 칸 이름 · 높이, 사진을 못 넣었을 때 안내, 사진 메뉴(다시 찍기 · 다른 사진 · 사진 빼기)
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

export '../../store/draft_store.dart' show Draft, DraftKeys;
export '../../ui/auto_draft.dart';
export '../../ui/draft_guard.dart';
import '../../services/photos.dart' show deniedMessage;
import '../../ui/feedback.dart' show errorText;
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import 'page_photo.dart' show cropCanceledMessage;
import 'photo_plate.dart' show PhotoPlate;

/// 갈피 글 칸(갈피 남기기 · 갈피 수정이 같은 이름 · 안내 · 높이, 2026-11-19 공통 규칙: 두 화면이 '문장' 160 · '문장 (줄바꿈으로…)' 190,
/// 메모 안내도 달랐다). 높이 역할은 kit ControlSize에 아직 없어 여기 한곳에 둔다
const markTextLabel = '문장', markTextHint = '마음에 남은 문장을 옮겨 적어 주세요', markTextHeight = 160.0;

/// 사진에서 고른 문장 칸(갈피 남기기, 2026-12-01 시안): 흰 바탕 회색 테, 한 줄 높이부터 글만큼 늘어난다(160 회색 칸이 아래 흐림에 덮여 덜 끝난 듯 보였다)
const markTextPickedHeight = 56.0;

/// 사진 갈피의 옮겨 적기 칸(갈피 수정)
const markTranscribeHeight = 120.0;

/// 갈피 메모 칸: 그 문장에 대한 내 생각(책 전체에 대한 글은 책 정보 › 평가의 책 메모, 2026-12-16 사용자 '작성 위치는 분리').
/// 나만 보는 메모, 공유 그림에는 '메모 포함해 공유'를 고를 때만 들어간다
const markMemoLabel = '갈피 메모 (선택)', markMemoHint = '이 문장에 대한 내 생각. 나만 볼 수 있어요', markMemoHeight = 80.0;

/// 사진을 넣지 못했을 때 안내(갈피 남기기 · 갈피 수정): 권한 거부 · 자르기 취소는 사용자가 고른 것이라 회색 안내, 그 밖은 오류(공통 규칙 11장).
/// 플랫폼 오류 원문은 화면에 보이지 않는다(errorText가 로그로). 고르기 취소는 조용히(null)
({String text, bool error})? photoFailNotice(String from, String reason, String? message) => switch (reason) {
      'denied' => (text: deniedMessage(from), error: false),
      'crop' => (text: cropCanceledMessage, error: false),
      'error' => (text: '사진을 가져오지 못했어요. ${errorText(message ?? reason)}', error: true),
      _ => null,
    };

/// 사진과 사진 메뉴(갈피 남기기 · 갈피 수정): 사진 바깥 오른쪽 위 작은 회색 '⋯'(2026-12-01 댓글 '밤티다': 사진 위 흰 원이 무거웠다).
/// 누르면 시트 (onPickText가 있으면) 문장 다시 고르기 · (onCrop이 있으면) 사진 자르기 · 다시 찍기 · 다른 사진 · (onRemove가 있으면) 사진 빼기.
/// 사진 아래 단추 줄(다시 찍기 · 다른 사진 · 사진 빼기)이 자리를 차지했다(2026-11-21 갈피 남기기 시안)
class PhotoWithMenu extends StatelessWidget {
  const PhotoWithMenu({super.key, required this.plate, required this.onCamera, required this.onLibrary, this.onRemove, this.onPickText, this.onCrop});
  final Widget plate;
  final VoidCallback onCamera, onLibrary;
  final VoidCallback? onRemove;

  /// 같은 사진에서 문장 다시 고르기(갈피 남기기, 2026-12-01)
  final VoidCallback? onPickText;

  /// 사진 자르기(원본 위에서 · 되돌리기, 2026-12-01 댓글)
  final VoidCallback? onCrop;

  /// 사진틀 양옆에 둘 자리(메뉴 단추가 틀 밖에 놓이고 눌리게). 부르는 쪽은 사진 폭을 내용 폭 - 2 × side 안으로 잡는다
  static const side = Space.hit - Space.s;

  Future<void> _menu(BuildContext context) => showSheet<void>(
        context,
        builder: (ctx) => ListGroup(children: [
          if (onPickText != null)
            ListItem(label: '문장 다시 고르기', icon: const LucideIcon('PenLine', color: AppColors.icon), onPress: () {
              Navigator.pop(ctx);
              onPickText!();
            }),
          if (onCrop != null)
            ListItem(label: '사진 자르기', icon: const LucideIcon('Crop', color: AppColors.icon), onPress: () {
              Navigator.pop(ctx);
              onCrop!();
            }),
          ListItem(label: '다시 찍기', icon: const LucideIcon('Camera', color: AppColors.icon), onPress: () {
            Navigator.pop(ctx);
            onCamera();
          }),
          ListItem(label: '다른 사진', icon: const LucideIcon('Image', color: AppColors.icon), onPress: () {
            Navigator.pop(ctx);
            onLibrary();
          }),
          if (onRemove != null)
            ListItem(label: '사진 빼기', danger: true, icon: const LucideIcon('Trash2', color: AppColors.danger), onPress: () {
              Navigator.pop(ctx);
              onRemove!();
            }),
        ]),
      );

  // 누르는 자리 48이 사진틀 오른쪽 위 모서리 바깥(테이프 반대쪽)에 오게. 부모 칸 밖은 눌리지 않아서(화면 여백으로 내밀면 반만 눌렸다)
  // 내용 폭 안 양옆에 자리를 두고 그 안에 놓는다. 사진이 넓어 자리가 모자라면 단추가 틀 쪽으로 들어온다
  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, c) {
        final p = plate;
        final pw = p is PhotoPlate ? p.width : c.maxWidth - side * 2;
        final s = math.max(0.0, math.min(side, (c.maxWidth - pw) / 2));
        return Center(
          child: SizedBox(
            width: pw + s * 2,
            child: Stack(children: [
              Padding(padding: EdgeInsets.symmetric(horizontal: s), child: plate),
              Positioned(right: 0, top: 0, child: _button(context)),
            ]),
          ),
        );
      });

  Widget _button(BuildContext context) => Semantics(
            container: true,
            button: true,
            label: '사진 메뉴',
            onTap: () => _menu(context),
            excludeSemantics: true,
            child: Pressable(
              onPress: () => _menu(context),
              // 누르는 자리 48, 보이는 것은 회색 점 세 개(바탕 없음)
              child: const SizedBox(
                width: Space.hit,
                height: Space.hit,
                child: Center(child: LucideIcon('MoreHorizontal', size: IconSize.small, color: AppColors.inkSoft)),
              ),
            ),
          );
}
