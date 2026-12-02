# 텍스트 · 상호작용 모션 — 구현 명세 영역 개요

작성 2026-11-09. 기획 근거: [기획 개요](../../planning/text-interaction-motion/00-overview.md)(결정 D1–D6).

## 목적

기획 영역 text-interaction-motion에서 확정한 범위를 구현할 수 있는 명세로 쓴다. 기능마다 명세 파일 하나를 두고, 명세 승인 뒤 구현한다.

## 범위

| 명세 | 기획 항목 | 상태 |
|---|---|---|
| [01-wait-command.md](01-wait-command.md) | B2 `wait` 명령 | 승인 2026-11-09, 구현 전 |
| [02-progress-stroke-cap.md](02-progress-stroke-cap.md) | B3 진행 링 `stroke_cap` | 승인 2026-11-09, 구현 전 |
| [03-animated-text.md](03-animated-text.md) | A1 — `animated_text` 위젯([ADR-0012](decisions/0012-animated-text-widget.md)가 D1 대체) | 구조 승인·구현 2026-12-02(0.30.0, 미발행) |
| 04 숫자 프리셋(`text_count`, `text_roll`) | A2 | 예정 |
| 05 SVG 선 그리기 | B1 | 예정 |

다루지 않는 것: 기획 개요의 «다루지 않는 것»과 같다(Lottie, 파티클, 스크롤 연동, 리스트 재정렬).

## 단계와 완료 기준

1. 명세 작성 — 기획 순서대로 01–02 → 03 → 04 → 05. 완료: 각 명세의 제안·검토 항목 결정, 사용자 승인.
2. 구현 — 승인된 명세 단위로. 01·02는 함께 0.26.0으로 낸다(가정). 완료: 명세의 수용 조건 테스트 통과, `docs/`, CHANGELOG.
3. 마무리 — 다섯 명세가 구현·검증되면 사용자 승인 후 `v1.0.md`로 통합한다.

## 용어

| 용어 | 뜻 |
|---|---|
| 소유 scope | 액션(`_action`)을 정의한 `_scope`. 이 scope가 사라지면 그 액션 흐름도 멈춘다 |
| 선언 전용 기능 | `_requires`에 적을 수 있지만 컴파일러가 사용 여부를 확인하지 않는 기능 이름 |
| 강제 기능 | 쓰는데 `_requires`에 없으면 컴파일 오류가 나는 기능 이름 |
