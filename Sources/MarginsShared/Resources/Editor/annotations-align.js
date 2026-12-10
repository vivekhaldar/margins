// Bounded Myers + patience-anchor text alignment for Margins annotations.
(() => {
  'use strict';

  function chooseMyersStep(v, k, d) {
    if (k === -d) return v.get(k + 1) ?? 0;
    if (k !== d && (v.get(k - 1) ?? -1) < (v.get(k + 1) ?? -1)) return v.get(k + 1) ?? 0;
    return (v.get(k - 1) ?? 0) + 1;
  }

  function backtrackMyers(trace, d, x0, y0, n, m) {
    const pairs = [];
    let px = n, py = m;
    for (let distance = d; distance >= 0; distance--) {
      const prior = trace[distance], diagonal = px - py;
      const moveDown = diagonal === -distance ||
        (diagonal !== distance && (prior.get(diagonal - 1) ?? -1) < (prior.get(diagonal + 1) ?? -1));
      const pk = moveDown ? diagonal + 1 : diagonal - 1;
      const previousX = prior.get(pk) ?? 0, previousY = previousX - pk;
      while (px > previousX && py > previousY) { pairs.push([x0 + --px, y0 + --py]); }
      px = previousX; py = previousY;
    }
    return pairs.reverse();
  }

  function myersAlign(a, b, x0, y0, n, m) {
    const limit = Math.min(n + m, 384), trace = [], started = Date.now();
    const v = new Map([[1, 0]]);
    for (let d = 0; d <= limit && Date.now() - started < 35; d++) {
      trace.push(new Map(v));
      for (let k = -d; k <= d; k += 2) {
        let x = chooseMyersStep(v, k, d), y = x - k;
        while (x < n && y < m && a[x0 + x] === b[y0 + y]) { x++; y++; }
        v.set(k, x);
        if (x >= n && y >= m) return backtrackMyers(trace, d, x0, y0, n, m);
      }
    }
    return null;
  }

  function uniqueWordTokens(s, lo, hi) {
    const out = new Map(), pattern = /[\p{L}\p{N}_]+|[^\s\p{L}\p{N}_]/gu;
    pattern.lastIndex = lo;
    for (let match; (match = pattern.exec(s)) && match.index < hi;) {
      if (match.index + match[0].length > hi) break;
      const prior = out.get(match[0]);
      out.set(match[0], prior === undefined ? {offset: match.index, length: match[0].length} : null);
    }
    return out;
  }

  function patienceAnchors(a, b, x0, ax, y0, by) {
    const left = uniqueWordTokens(a, x0, ax), right = uniqueWordTokens(b, y0, by);
    const candidates = [...left]
      .filter(([word, value]) => value && right.get(word))
      .map(([word, value]) => ({a: value.offset, b: right.get(word).offset, length: value.length}))
      .sort((p, q) => p.a - q.a);
    const tails = [], indexes = [], previous = [];
    candidates.forEach((value, index) => {
      let lo = 0, hi = tails.length;
      while (lo < hi) { const mid = (lo + hi) >> 1; if (tails[mid] < value.b) lo = mid + 1; else hi = mid; }
      previous[index] = lo ? indexes[lo - 1] : -1;
      tails[lo] = value.b; indexes[lo] = index;
    });
    const anchors = [];
    for (let i = indexes[tails.length - 1]; i !== undefined && i >= 0; i = previous[i]) anchors.push(candidates[i]);
    return anchors.reverse();
  }

  function trimSurrogatePairs(a, b, matches) {
    const high = code => code >= 0xD800 && code <= 0xDBFF, low = code => code >= 0xDC00 && code <= 0xDFFF;
    return matches.flatMap(match => {
      let {a: x, b: y, length} = match;
      if ((low(a.charCodeAt(x)) && high(a.charCodeAt(x - 1))) || (low(b.charCodeAt(y)) && high(b.charCodeAt(y - 1)))) { x++; y++; length--; }
      if ((high(a.charCodeAt(x + length - 1)) && low(a.charCodeAt(x + length))) || (high(b.charCodeAt(y + length - 1)) && low(b.charCodeAt(y + length)))) length--;
      return length > 0 ? [{a: x, b: y, length}] : [];
    });
  }

  // Bounded Myers alignment. Prefix/suffix make ordinary typing constant in the
  // unchanged text. If the edit budget is exhausted, unique word anchors retain
  // confidently unchanged regions; unmatched text is explicitly uncertain.
  function align(a, b) {
    const result = [];
    let complete = true;
    const add = (x, y, length) => {
      if (!length) return;
      const last = result[result.length - 1];
      if (last && last.a + last.length === x && last.b + last.length === y) last.length += length;
      else result.push({a: x, b: y, length});
    };
    function segment(x0, x1, y0, y1, depth = 0) {
      let prefix = 0;
      while (x0 + prefix < x1 && y0 + prefix < y1 && a[x0 + prefix] === b[y0 + prefix]) prefix++;
      add(x0, y0, prefix); x0 += prefix; y0 += prefix;
      let suffix = 0;
      while (x1 - suffix > x0 && y1 - suffix > y0 && a[x1 - suffix - 1] === b[y1 - suffix - 1]) suffix++;
      const ax = x1 - suffix, by = y1 - suffix, n = ax - x0, m = by - y0;
      if (n && m) {
        const pairs = myersAlign(a, b, x0, y0, n, m);
        if (pairs) {
          pairs.forEach(pair => add(pair[0], pair[1], 1));
        } else {
          // A patience-style fallback handles long documents with many separate
          // edits without an unbounded quadratic diff or invented attribution.
          const anchors = depth < 5 ? patienceAnchors(a, b, x0, ax, y0, by) : [];
          if (anchors.length) {
            let x = x0, y = y0;
            for (const anchor of anchors) {
              segment(x, anchor.a, y, anchor.b, depth + 1);
              add(anchor.a, anchor.b, anchor.length);
              x = anchor.a + anchor.length; y = anchor.b + anchor.length;
            }
            segment(x, ax, y, by, depth + 1);
          } else complete = false;
        }
      }
      add(x1 - suffix, y1 - suffix, suffix);
    }
    segment(0, a.length, 0, b.length);
    return {matches: trimSurrogatePairs(a, b, result), complete};
  }

  function flatten(records) {
    let text = '';
    const list = records.map((record, index) => {
      if (index) text += '\n';
      const value = Object.assign({}, record, {globalStart: text.length});
      text += record.text;
      return value;
    });
    return {text, records: list};
  }

  const active = records => records.filter(record => record.side !== 'original');

  function project(spans, matches) {
    const out = [];
    for (const match of matches) for (const span of spans) {
      if (span.end <= match.a) continue;
      if (span.start >= match.a + match.length) break;
      const start = Math.max(span.start, match.a), end = Math.min(span.end, match.a + match.length);
      if (end > start) out.push(Object.assign({}, span, {start: match.b + start - match.a, end: match.b + end - match.a}));
    }
    return out.sort((a, b) => a.start - b.start || a.end - b.end);
  }

  function mapRange(start, end, matches) {
    const pieces = matches.filter(match => match.a < end && match.a + match.length > start);
    const count = pieces.reduce((sum, match) => sum + Math.min(end, match.a + match.length) - Math.max(start, match.a), 0);
    if (!pieces.length || count < Math.min(end - start, Math.max(2, (end - start) * 0.5))) return null;
    const first = pieces[0], last = pieces[pieces.length - 1];
    return {start: first.b + Math.max(0, start - first.a), end: last.b + Math.min(last.length, end - last.a)};
  }

  const spanKey = value => value.blockId + ':' + (value.side || 'live');
  const sameSpanOrigin = (a, b) => a.origin === b.origin && (a.runId || '') === (b.runId || '') && (a.parentRunId || '') === (b.parentRunId || '');

  function coalesceSpans(spans) {
    const groups = new Map();
    for (const span of spans) {
      if (span.end <= span.start) continue;
      const k = spanKey(span);
      if (!groups.has(k)) groups.set(k, []);
      groups.get(k).push(span);
    }
    const out = [];
    for (const list of groups.values()) {
      let last = null;
      for (const span of list.sort((a, b) => a.start - b.start || a.end - b.end)) {
        if (last && span.start <= last.end && sameSpanOrigin(last, span)) {
          if (span.end > last.end) last.end = span.end;
        } else {
          last = Object.assign({}, span);
          out.push(last);
        }
      }
    }
    return out;
  }

  globalThis.MarginsAnnotationAlignment = Object.assign(align, {flatten, active, project, mapRange, coalesceSpans});
})();
