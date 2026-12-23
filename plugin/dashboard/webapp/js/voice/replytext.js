// 헤드 답 하나의 글을 조각(message.delta)에서 모은다. 조각은 다시 받을 수 없어, 놓치면 조회한 글로 메운다(맥 VoiceReplyText).

export function createReplyText() {
  const pieces = new Map(); // 조각 번호 → 글
  let joined = '';          // 0번부터 빠짐없이 이어진 글
  let next = 0;             // 그다음 번호
  let snapshot = null;      // 조회한 진행 중 글. floor보다 앞선 조각은 모두 들어 있다.
  let floor = 0;
  let pendingFloor = 0;
  let isFinal = false;

  /** 조회한 글의 끝이 새 조각의 앞부분과 겹치는 만큼 빼고 잇는다. */
  function withSnapshot() {
    const later = [...pieces.keys()].filter((index) => index >= floor && index >= next).sort((a, b) => a - b);
    let tail = '';
    let overlap = 0;
    for (const [offset, index] of later.entries()) {
      if (index !== later[0] + offset) break;
      tail += pieces.get(index);
      if (snapshot.endsWith(tail)) overlap = tail.length;
    }
    return snapshot + tail.slice(overlap);
  }

  return {
    /** 같은 번호가 다시 오거나 답이 끝난 뒤 온 조각은 버린다. */
    add(index, text) {
      if (isFinal || pieces.has(index)) return;
      pieces.set(index, text);
      while (pieces.has(next)) {
        joined += pieces.get(next);
        next += 1;
      }
    },
    /** 지금까지의 글을 조회하기 직전에 부른다. 여기까지 받은 조각은 조회한 글에 들어 있다. */
    willFetch() {
      pendingFloor = Math.max(-1, ...pieces.keys()) + 1;
    },
    fetched(text) {
      if (isFinal) return;
      snapshot = text;
      floor = pendingFloor;
    },
    /** 끝난 답의 전체 본문으로 확정한다. */
    complete(text) {
      joined = text;
      snapshot = null;
      pieces.clear();
      isFinal = true;
    },
    text: () => (snapshot === null || snapshot.length < joined.length ? joined : withSnapshot()),
  };
}
