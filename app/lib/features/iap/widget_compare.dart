// 스토어 '책장 위젯': 휴대폰 홈 화면에 놓인 기본 위젯과 투명 위젯을 나란히 견준다(2026-12-15 사용자 시안).
// 휴대폰과 배경은 시안 그림(assets/store/phone.webp), 위젯은 사용자 책장의 첫 줄을 앱이 그린 것. 앱 자리에는 시안의 다른 회사 앱 로고 대신
// 같은 자리 · 같은 크기의 일반 아이콘을 둔다(유료 상품 화면에 남의 상표를 쓰지 않는다).
library;

import 'package:flutter/material.dart';

import '../../scene_config/skin.dart';
import '../../ui/kit.dart';
import '../../ui/theme.dart';
import '../home/lock_icon.dart';
import 'store_shelf.dart';

class WidgetCompare extends StatelessWidget {
  const WidgetCompare({super.key, required this.skin, required this.locked, required this.height});
  final SkinChoice skin;

  /// 휴대폰 그림과 이름이 함께 들어갈 높이(낮은 화면에서는 그림을 줄인다)
  final double height;

  /// 투명 위젯이 구독으로 잠겨 있는지
  final bool locked;

  @override
  Widget build(BuildContext context) {
    final name = MediaQuery.textScalerOf(context).scale(AppType.row.fontSize!) * AppType.row.height!;
    final phone = (height - Space.m - name).clamp(_Phone.size.height * 0.8, _Phone.size.height);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(child: _Phone(skin: skin, clear: false, locked: false, height: phone)),
        const SizedBox(width: Space.m),
        Flexible(child: _Phone(skin: skin, clear: true, locked: locked, height: phone)),
      ],
    );
  }
}

/// 그림 안 앱 자리: (가운데 x, y, 반지름, 바탕색, 아이콘 색, 아이콘). 좌표는 휴대폰 그림 크기(134×260) 기준
const _apps = <(double, double, double, int, int, String)>[
  (28.3, 164.3, 8.3, 0xFFFFFFFF, 0xFF2F9E57, 'Play'),
  (54.3, 164.3, 8.3, 0xFFFFFFFF, 0xFFE8A33D, 'Image'),
  (80.7, 164.3, 8.3, 0xFFFFFFFF, 0xFFD9534F, 'Heart'),
  (106.7, 164.3, 8.3, 0xFFFFFFFF, 0xFF3E7BD6, 'MapPin'),
  (28.3, 188, 8.3, 0xFFB65FA3, 0xFFFFFFFF, 'Camera'),
  (54.3, 188, 8.3, 0xFFF2C94C, 0xFF4A3A2A, 'MessageCircle'),
  (80.7, 188, 8.3, 0xFF3FA66B, 0xFFFFFFFF, 'Music'),
  (106.7, 188, 8.3, 0xFFFFFFFF, 0xFF3E7BD6, 'Calendar'),
  (26.3, 223.3, 8.7, 0xFF3FA66B, 0xFFFFFFFF, 'Phone'),
  (53.7, 223.3, 8.7, 0xFF3E8EEB, 0xFFFFFFFF, 'Mail'),
  (81, 223.3, 8.7, 0xFFFFFFFF, 0xFF3E7BD6, 'Search'),
  (108.3, 223.3, 8.7, 0xFFFFFFFF, 0xFF4E5968, 'BookOpen'),
];

class _Phone extends StatelessWidget {
  const _Phone({required this.skin, required this.clear, required this.locked, required this.height});
  final SkinChoice skin;
  final bool clear, locked;
  final double height;

  static const size = Size(134, 260);

  /// 기본 위젯의 흰 틀(양옆 · 위 · 아래 여백, 모서리)과 투명 위젯의 판 자리
  static const _frame = Rect.fromLTWH(9.6, 78, 115.4, 0), _pad = EdgeInsets.fromLTRB(3.8, 3, 3.8, 5), _radius = 6.0;
  static const _boardLeft = 10.0, _boardWidth = 114.0, _boardBottom = 139.6;

  @override
  Widget build(BuildContext context) {
    final name = clear ? '투명 위젯' : '기본 위젯';
    final art = StoreRowArt(skin: skin, bare: clear);
    return Semantics(
      container: true,
      image: true,
      label: [name, clear ? '홈 화면 배경 위에 책과 선반만 보여요' : '벽이 있는 책장이 보여요', if (locked) '플러스'].join(', '),
      excludeSemantics: true,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          height: height,
          child: FittedBox(
            child: SizedBox(
              width: size.width,
              height: size.height,
              child: Stack(children: [
                Positioned.fill(child: Image.asset('assets/store/phone.webp', fit: BoxFit.fill, filterQuality: FilterQuality.medium)),
                if (clear)
                  Positioned(left: _boardLeft, width: _boardWidth, top: _boardBottom - _boardWidth / StoreRowArt.aspect, child: art)
                else
                  Positioned(
                    left: _frame.left,
                    width: _frame.width,
                    top: _frame.top,
                    child: Container(
                      padding: _pad,
                      decoration: BoxDecoration(
                        color: Color(0xFF000000 | wallSkins[skin.wall]!.color),
                        borderRadius: BorderRadius.circular(_radius),
                        boxShadow: const [Shape.floatShadow],
                      ),
                      child: art,
                    ),
                  ),
                for (final (x, y, r, fill, ink, icon) in _apps)
                  Positioned(
                    left: x - r,
                    top: y - r,
                    width: r * 2,
                    height: r * 2,
                    child: DecoratedBox(
                      decoration: BoxDecoration(color: Color(fill), shape: BoxShape.circle),
                      child: Center(child: LucideIcon(icon, size: r * 1.15, color: Color(ink), stroke: 2.4)),
                    ),
                  ),
              ]),
            ),
          ),
        ),
        const SizedBox(height: Space.m),
        Row(mainAxisSize: MainAxisSize.min, children: [
          Flexible(child: Text(name, style: AppType.row)),
          if (locked) const Padding(padding: EdgeInsets.only(left: Space.xs), child: LockIcon(scale: 0.4)),
        ]),
      ]),
    );
  }
}
