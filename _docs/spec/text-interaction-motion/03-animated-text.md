# TIM-03 · 글자 단위 텍스트 효과 위젯 `animated_text`

> 문서 규격: SDD 0.1 · 상태: 구현 2026-12-02(0.30.0, 미발행) · 구조 승인 2026-12-02(사용자).

## 01. 문서 관리

| 항목 | 내용 |
|---|---|
| 문서 ID / 버전 | TIM-03 / 0.1 |
| 최종 갱신 | 2026-12-02 |
| 책임자 / 검토자 | 미지정 |
| 승인 상태 | 구조 승인 2026-12-02(사용자, "응 animated_text로 진행해"). 구현 0.30.0 |
| 변경 범위 | 새 내장 위젯 `animated_text`, 강제 기능 `animated_text_v1`, `effect.type` 검증, `text` · `rich_text`와 공유하는 내용 변환 함수 |

## 02. 문제와 목표

`_motion`은 노드를 바깥에서 감싸므로 글자 · 단어 · 줄에 닿지 못한다. 목표: 템플릿이 텍스트를 단위별로 움직이는 효과(등장 · 타자 · 뒤섞임 · 물결 · 형광펜 · 마스크)를 선언한다. 기존 `text` · `rich_text` · `_motion` 경로는 동작이 바뀌지 않는다.
판정 기준: 08절 수용 조건 전부 통과.

## 03. 범위와 비범위

포함: A1 등장 · 퇴장 효과 10종, 한글 자모 타자, 기능 선언, 위젯 문서, CHANGELOG.

비범위: 숫자 효과(A2 `count` · `roll`), 텍스트 교체(swap) 효과, 시각 줄 단위(soft wrap) 분할, 오른쪽→왼쪽 텍스트의 효과.

관련: [ADR-0012](decisions/0012-animated-text-widget.md)(기획 D1 대체), 기획 [00-overview](../../planning/text-interaction-motion/00-overview.md) A1 · «필수 성질».

## 04. 사용자와 사용 시나리오

- 온보딩 제목이 한 글자씩 올라온다(`rise`).
- 챗봇 말풍선이 한글 IME처럼 자모 단위로 타이핑된다(`typewriter`, `unit: jamo`).
- 보상 금액 아래 설명이 형광펜으로 칠해진다(`highlight`).
- 버튼 문구가 바뀔 때 `trigger`로 다시 재생한다.

## 05. 정책·가정·제약

- 배치는 한 번, 그리기만 다르다: 문단은 `RenderParagraph`를 상속한 렌더 객체가 배치하고 `paint`만 바꾼다. 크기 · 줄바꿈 · 기준선 · 선택 · 의미 정보는 같은 인자의 `Text`와 같다.
- 실패는 위젯 안에 머문다: 효과를 그릴 수 없으면 평문 텍스트를 한 번 그린다. 예외를 밖으로 던지지 않는다.
- 결정(촉진자 2026-12-02): `highlight`만 끝 상태와 축소 모션에서 띠를 남긴다. 나머지 효과의 끝 상태는 평문 텍스트와 같다.
- 결정(촉진자 2026-12-02): `mask` · `highlight` 시간은 명시적 `\n` 줄 수로 계산한다(계획 시점에 시각 줄 수를 모른다). 200 상한은 grapheme 수로 센다.

## 06. 요구사항 목록

| ID | 요구사항 |
|---|---|
| AT-R1 | `animated_text`를 쓰는데 루트 `_requires`에 `animated_text_v1`이 없으면 컴파일 오류 |
| AT-R2 | 리터럴 `effect`에 `type`이 없거나 모르는 리터럴 `type`이면 검증 오류. 바인딩된 `effect` · `type`은 검사하지 않고 실행 중 모르는 값이면 평문 |
| AT-R3 | `value` · `spans`는 `text` · `rich_text`와 같은 규칙(관대한 문자열화, 잘못된 span 무시). 둘 다 있으면 `spans`(리스트일 때)가 이긴다 |
| AT-R4 | 끝 상태의 크기 · 줄 수 · 기준선 · span 스타일이 같은 속성의 `text` / `rich_text`와 같다 |
| AT-R5 | 축소 모션이면 첫 프레임부터 끝 상태(평문) |
| AT-R6 | 재생 중에도 의미 라벨은 전체 텍스트(또는 `semantics_label`) |
| AT-R7 | 계획 곡선은 선형이고, 템플릿 `curve`는 단위별 보간에만 쓴다. 타자는 진행도에 선형으로 비례해 드러난다 |
| AT-R8 | 자모 타자는 07절 참조 순서와 정확히 같다 |
| AT-R9 | 시차 효과의 전체 길이 = 단위 길이 + 시차 × (n − 1). spring 곡선 이름은 단위 길이를 정한다 |
| AT-R10 | 재생 중 내용이 바뀌면 즉시 끝 상태(새 내용 평문), 시작 전에 바뀌면 새 내용으로 정상 재생 |
| AT-R11 | 오른쪽→왼쪽 문자, 말줄임, 200 grapheme 초과, 10초 초과에서 평문, 예외 없음 |
| AT-R12 | 측정 실패 시 평문 한 번, 예외 없음, 캔버스 상태 누수 없음 |
| AT-R13 | ZWJ 이모지 · 결합 문자 · 합자에서 색인 오류 없음, 끝 상태 평문과 같음 |
| AT-R14 | `wave`는 기본 반복하고 자기 렌더 객체가 repaint boundary. `on: exit`은 거꾸로 재생 |
| AT-R15 | `lib/src/runtime/widget/` 파일은 `lib/src/runtime/interpreter/`를 import하지 않는다(아키텍처 테스트) |

## 07. 기능 상세

### 템플릿

```yaml
_requires: [animated_text_v1]
_type: animated_text
value: "툭머니와 툭포인트,\n어떻게 다를까요?"   # 또는 spans: [{value, style}, ...]
style: { font_size: 22, font_weight: w700 }
# text_align / max_lines / overflow / soft_wrap / text_direction / semantics_label — text와 같다
effect: { type: typewriter, unit: jamo, speed: 40, delay: 200, trigger: '${step}' }
```

`effect` 공통 스케줄 키(`_motion`과 같음): `delay`, `curve`, `trigger`, `on: enter|exit|both`, `start`, `repeat`, `repeat_delay`, `exit_delay`. `effect`가 없으면 평문이다(오류 아님).

### 효과와 기본값

| `type` | 동작 | 자기 키(기본값) |
|---|---|---|
| `rise` | 단위마다 아래에서 올라오며 나타남 | `unit` grapheme, `stagger` 30, `duration` 500(단위당), `distance` 14, `curve` ease_out_cubic |
| `fade` | 단위마다 나타남 | `unit`, `stagger` 30, `duration` 400, `curve` ease_out |
| `blur` | 흐림 → 선명 + 나타남 | `unit`, `stagger` 30, `duration` 500, `blur` 8(sigma), `curve` ease_out |
| `pop` | 0.4배 → 넘침 → 1배 + 나타남 | `unit`, `stagger` 30, `duration` 450, `curve` ease_out_back |
| `typewriter` | 한 타씩 나타남, 선택적 캐럿 | `unit` grapheme \| jamo, `speed` 50(타당 ms), `caret` false, `caret_color`(글자색) |
| `scramble` | 무작위 글자가 왼쪽부터 정답으로 고정 | `speed` 40(프레임 ms), `cycles` 8(고정 전 프레임) |
| `split_flap` | 플랩 타일 위에서 넘어가다 멈춤 | `speed` 60, `cycles` 10, `flap_color` #1F000000 |
| `wave` | 글자별 위아래 사인 이동, 기본 반복 | `amplitude` 4, `stagger` 60(위상), `duration` 1200(주기) |
| `highlight` | 줄마다 왼쪽→오른쪽 형광펜 띠 | `color` #66FFD54F, `height` 0.4(줄 높이 비율, 아래 기준), `duration` 600(줄당), `curve` ease_in_out |
| `mask` | 줄마다 자기 클립 아래에서 올라옴 | `stagger` 120, `duration` 600(줄당), `curve` ease_out_cubic |

단위: `grapheme`은 공백이 아닌 grapheme 하나, `word`는 공백 없는 연속, `line`은 명시적 `\n` 줄. soft wrap된 시각 줄은 한 hard 줄 안에서 함께 움직인다. 공백은 다음 단위의 색인을 받는다. 단위 색인은 문자열 기준이며 [0, n−1]로 자른다. `scramble` · `split_flap`에서 공백은 뒤섞이지 않는다. 한글 칸은 무작위 한글 음절, 그 밖은 A–Z0–9를 돌며, 무작위성은 (칸 색인, 시간 버킷)에서 결정적이다.

### 시간

- 시차 효과: 전체 = 단위 길이 + 시차 × (n − 1), n = 단위 수(`mask`는 `\n` 줄 수). 단위 길이는 `duration`, 없으면 spring 곡선 이름의 정착 시간, 없으면 기본값.
- `typewriter`: 전체 = 타 수 × `speed`. 진행도 t에서 floor(t × 타 수)타가 보인다.
- `scramble` · `split_flap`: 전체 = (n − 1 + `cycles`) × `speed`. 칸 i는 (i + `cycles`) 프레임에 고정된다.
- `wave`: 한 다리 = `duration`(주기), 기본 반복. 진행도 0 · 1에서 평문.
- `highlight`: 전체 = `duration` × `\n` 줄 수. 그리기 시점의 시각 줄 수 L에 대해 줄 k는 [k/L, (k+1)/L] 구간에 칠해진다.
- 계획 곡선은 항상 선형이다. `MotionPlan.from`에서는 스케줄 키만 쓴다.
- 상한: 200 grapheme 초과 또는 전체 10초 초과면 효과를 끄고 평문. 단위 0개(빈 텍스트 · 공백만)면 평문.

### 한글 자모 타자(`unit: jamo`)

U+AC00 기준 유니코드 산술(초성 19 × 중성 21 × 종성 28)만 쓴다. 초성 → (겹모음 분해: 와 = ㅇ→오→와) → 종성 없는 음절 → (겹받침 분해) → 완성 음절. 종성 없는 음절 바로 뒤 음절의 초성이 종성이 될 수 있으면(ㄸ · ㅃ · ㅉ 제외) 먼저 앞 음절의 받침으로 보인다. 한글이 아닌 grapheme은 한 타.

참조 순서 "쇼핑몰 와 툭": ㅅ | 쇼 | 숖 | 쇼피 | 쇼핑 | 쇼핑ㅁ | 쇼핑모 | 쇼핑몰 | 쇼핑몰␠ | 쇼핑몰 ㅇ | 쇼핑몰 오 | 쇼핑몰 와 | 쇼핑몰 와␠ | 쇼핑몰 와 ㅌ | 쇼핑몰 와 투 | 쇼핑몰 와 툭.

### 구조

- `lib/src/runtime/widget/catalog/custom/animated_text/`: `animated_text_widget.dart`(속성 해석 · 상한 · `MotionWrapper` 조합), `animated_text_paragraph.dart`(`Text.build`를 따르는 잎 위젯과 `RenderAnimatedParagraph`), `animated_text_effects.dart`(효과 10종 = `TextMotion`), `animated_text_units.dart`(grapheme · 단위 · 타 분석), `animated_text_hangul_jamo.dart`(자모 순서).
- `lib/src/runtime/widget/util/text_content.dart`: `text` · `rich_text` · `animated_text`가 공유하는 `value` / `spans` 변환. `text` · `rich_text`는 전과 같은 `Text` / `Text.rich`를 같은 인자로 만든다.
- 효과는 `Motion`의 하위 클래스다. `frame`은 진행도를 잎에 그대로 넘기고(InheritedWidget 없음), 렌더 객체는 `markNeedsPaint`만 한다. 위젯은 interpreter를 import하지 않는다.

### 그리기

- 평문 한 번(`super.paint`): 진행도 ≥ 1, 축소 모션(`MediaQuery.maybeDisableAnimationsOf`를 직접 읽음), 재생 중 내용 변경으로 끝난 경우, 그리고 대체 조건.
- 대체 조건(내용이 바뀔 때까지 유지): 강한 오른쪽→왼쪽 문자 또는 `text_direction: rtl`, 말줄임(`didExceedMaxLines`), 200 grapheme 초과, 선택 영역 안(`SelectionArea` — 선택 레이어가 캔버스 상태를 끊는다), 측정 · 그리기 중 예외(디버그 로그).
- 재생 중: 시각 줄마다 grapheme 선택 상자(`BoxHeightStyle.max`)로 칸을 나눈다. 칸 i는 i의 왼쪽 끝에서 i+1의 왼쪽 끝까지, 줄의 처음 · 끝 칸과 첫 줄 위 · 끝 줄 아래는 그리기 경계 밖으로 넓힌다(그림자 · 이탤릭 돌출). 자기 상자가 없는 grapheme(합자 안)은 앞 칸에 합쳐지고, 합친 칸은 첫 grapheme의 단위를 받는다.
- 칸마다 문단 전체를 칸의 변환된 공간에서 클립해 그린다. 불투명도 · 흐림 레이어는 전환 중인 칸에만 쓴다. `mask`만 클립을 고정한 채(줄 상자 높이) 움직인다.
- 대체 글자(자모 조립 · 받침 이월 · 뒤섞임 · 플랩)는 그 위치 스타일의 작은 `TextPainter`(캐시)로 칸 가운데에 그리고 칸으로 클립한다.
- 캐럿(타자)은 마지막으로 드러난 칸 뒤에 그리고, 재생 중에만 깜박인다.

### 내용 변경 · 퇴장

- 재생 중(0 < t < 1) 내용 문자열이 바뀌면 즉시 끝 상태(새 내용 평문). 다시 재생하려면 `trigger`가 필요하다.
- 시작 전(t = 0) 바뀌면 새 내용과 개수로 계획을 다시 세워 정상 재생한다. 빈 내용(단위 0개)에서는 `MotionWrapper`를 두지 않으므로, 내용이 생기면 새로 붙어 등장을 재생한다.
- 퇴장(`on: exit|both`)은 presence 슬롯이 퇴장 동안 고정해 주는 내용과 길이를 쓴다.

### 오류

| 조건 | 결과 |
|---|---|
| `animated_text` 사용, `animated_text_v1` 미선언 | 컴파일 오류 `"animated_text" needs "animated_text_v1" in "_requires".` |
| 리터럴 `effect`에 `type` 없음 | 검증 오류 `"effect" needs a "type" ...` |
| 모르는 리터럴 `effect.type` | 검증 오류 `unknown animated_text effect "<type>" ...` |
| 실행 중 모르는 바인딩 `type` | 평문, 디버그 로그 |

## 08. 수용 조건

| 사례 | 요구사항 | 테스트 |
|---|---|---|
| 1 | AT-R1 | `test/src/compile/compiler/animated_text_compile_test.dart` «animated_text_v1 gate» |
| 2 | AT-R2 | 같은 파일 «effect.type», `builtin_language_parity_test.dart` «animated_text effect names» |
| 3 | 기존 경로 불변 | `test/src/runtime/widget/catalog/animated_text/animated_text_test.dart` «existing text path» |
| 4 | AT-R3 · R4 | 같은 파일 «end state» |
| 5 | AT-R5 | «reduced motion shows the final static text on the first frame» |
| 6 | AT-R6 | «semantics» |
| 7 | AT-R7 | «typewriter reveals graphemes linearly despite a non-linear curve» |
| 8 | AT-R8 | `animated_text_hangul_jamo_test.dart` |
| 9 | AT-R9 | «timing» |
| 10 | AT-R10 | «content changes» |
| 11 | AT-R11 | «fallbacks draw static text without throwing» |
| 12 | AT-R12 | «a geometry failure paints the plain text once, balanced» |
| 13 | AT-R13 | «ZWJ emoji, combining marks and ligatures end as plain text» |
| 14 | AT-R14 | «wave and exit» |
| 15 | AT-R15 | `test/architecture_boundary_test.dart` «widgets never import the interpreter» |

## 09. 비기능 요구사항과 관측

- 진행도 변화는 다시 그리기만 한다. 배치는 텍스트 · 스타일 · 제약이 바뀔 때만.
- 칸마다 문단을 다시 그리므로 비용은 칸 수에 비례한다(상한 200). 성능 판단은 기기 profile 실측으로 한다(미측정).
- 실패는 `EngineLog.widget.stilled` 디버그 로그로만 남는다.

## 10. 구현 계획

구현 완료(0.30.0). 순서: 컴파일 게이트 · 검증 → 자모 순서 → 잎 · 렌더 객체 → 효과 → 문서.

## 11. 검증 결과와 출시 판정

- 2026-12-02: `fvm flutter test` 전체 통과, `fvm flutter analyze` 새 경고 없음. 기기 실측 · 골든은 하지 않음. 발행 전.

## 12. 미결정 사항과 변경 이력

- 미결: 없음.
- 2026-12-02 0.1 작성(구현과 함께).

## 13. 참고 기준

- Flutter 3.50.0 `widgets/text.dart`(`Text.build`), `rendering/paragraph.dart`(`RenderParagraph`).
- Unicode 한글 음절 분해(U+AC00, 19 × 21 × 28).
