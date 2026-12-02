# ADR-0012 · 텍스트 효과는 `_motion` 프리셋이 아니라 `animated_text` 위젯이다

- 상태: 승인 2026-12-02(사용자, "응 animated_text로 진행해")
- 대체: 기획 [D1](../../../planning/text-interaction-motion/00-overview.md#결정)(텍스트 효과를 `text` · `rich_text`의 `_motion` 프리셋으로 선언)
- 관련: [TIM-03](../03-animated-text.md)

## 맥락

D1은 `_motion: { type: text_rise, ... }`처럼 텍스트 효과를 `_motion` 프리셋으로 두고, `text` · `rich_text`가 효과를 받아 직접 그리게 하자고 했다. 그러려면 일반 노드 빌드 경로(`node_builder`)가 "이 노드가 텍스트이고 프리셋이 텍스트용이면 바깥에서 감싸지 말고 위젯에 넘긴다"는 특례를 가져야 하고, `_motion`은 "노드를 바깥에서 감싼다"와 "위젯 안에서 그린다" 두 뜻을 갖게 된다.

## 결정

텍스트 효과는 명시적인 내장 위젯 `animated_text`로 제공한다. 내용 속성(`value` / `spans`)과 텍스트 속성은 `text` · `rich_text`와 같고, 효과는 `effect` 맵(`type` + 효과별 키 + `_motion` 스케줄 키)으로 받는다. 위젯은 스스로 `MotionWrapper`를 조합해 시작 게이트 · presence · trigger · repeat · 축소 모션 처리를 재사용한다. 강제 기능 `animated_text_v1`로 연다.

## 근거

- 일반 노드 빌드 경로에 특례가 없다. `text` · `rich_text` · `_motion` 경로는 동작이 그대로다.
- `_motion`은 한 가지 뜻(노드를 바깥에서 감싼다)을 유지한다.
- 실패(측정 실패 · 한계 초과 등)가 위젯 안에 머물고 평문 텍스트로 떨어진다.
- 나중에 `text`에 암묵적 설탕(sugar)을 더하는 것은 하위 호환으로 가능하지만, 프리셋으로 먼저 내면 거둘 수 없다.

## 결과

- 숫자 효과(A2 `count` · `roll`)와 텍스트 교체 효과는 이 결정 범위 밖이다.
- 기획 «필수 성질»(원문과 같은 줄바꿈, grapheme 처리, 접근성 라벨 = 전체 텍스트, 축소 모션 = 끝 상태, span 스타일 유지)은 그대로 적용한다.
