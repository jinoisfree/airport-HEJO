# 합성 프레임 처리 측정

개인 화면을 읽지 않고 1280×720 RGB 1장(2,764,800바이트)을 메모리에서 압축하고 Base64로 변환한 뒤 역변환해 원본과 대조했다. Python 3.14.8, zlib 1.2.12, 임시 HOME과 HERMES_HOME에서 실행했다. 각 패턴별 예열 3회 후 30회 측정했다. p95는 오름차순 29번째다.

| 입력 | Base64 최소~최대 바이트 | 처리 p95(ms) | 마지막 입력 1회 추가 할당 최고치(바이트) |
|---|---:|---:|---:|
| 두 색 세로 띠 | 19,612~19,612 | 2.41 | 8,386,392 |
| 난수 픽셀 | 3,687,536~3,687,536 | 42.44 | 14,805,259 |

같은 해상도에서도 난수 입력은 두 색 화면에 비해 약 188배 큰 본문을 만들었다. 화면 크기와 전송 바이트 모두 제한해야 한다. 최신 화면 한 장만 보관하더라도 처리 중 임시 버퍼가 필요하다. 추가 할당은 입력 생성 후 tracemalloc이 관측한 값으로 프로세스 전체 메모리나 GPU 사용량을 포함하지 않는다.

이는 입력 복잡도에 따른 비용 차이를 확인하는 합성 시험이다. 실제 코덱·전송 형식은 결정 전이다. 캡처·네트워크·UI 표시·동시 사용자·게스트 부하와 화면 갱신 간격은 측정하지 않았다. 제품 지연 기준은 [실증 조건](handoff.md)에 따라 별도로 정한다.

## 재현 코드

임시 환경의 Python에서 아래 코드를 실행한다. 시간 측정과 메모리 측정을 분리했다.

```python
import base64, random, time, tracemalloc, zlib, sys
print(sys.version.split()[0], zlib.ZLIB_RUNTIME_VERSION)
n = 1280 * 720 * 3
def exchange(raw):
    wire = base64.b64encode(zlib.compress(raw, 1))
    assert zlib.decompress(base64.b64decode(wire, validate=True)) == raw
    return len(wire)
for kind in ("bands", "noise"):
    rng = random.Random(42)
    times, sizes = [], []
    for i in range(33):
        raw = (bytes([i, 64, 128]) * 640 + bytes([255, 240, 225]) * 640) * 720 if kind == "bands" else rng.randbytes(n)
        t = time.perf_counter_ns()
        size = exchange(raw)
        elapsed = (time.perf_counter_ns() - t) / 1e6
        if i >= 3:
            sizes.append(size)
            times.append(elapsed)
    tracemalloc.start()
    exchange(raw)
    peak = tracemalloc.get_traced_memory()[1]
    tracemalloc.stop()
    print(kind, min(sizes), max(sizes), round(sorted(times)[28], 2), peak)
```
