// Bounded Myers alignment with patience-style word-anchor fallback.
// Exposed for both AnnotationEngine and standalone alignment regression tests.
(() => {
  'use strict';

  function myersSearch(a, b, x0, y0, n, m) {
    const limit = Math.min(n + m, 384), trace = [], started = Date.now();
    let v = new Map([[1, 0]]);
    for (let d = 0; d <= limit && Date.now() - started < 35; d++) {
      trace.push(new Map(v));
      for (let k = -d; k <= d; k += 2) {
        let x = (k === -d || (k !== d && (v.get(k - 1) ?? -1) < (v.get(k + 1) ?? -1)))
          ? (v.get(k + 1) ?? 0) : (v.get(k - 1) ?? 0) + 1;
        let y = x - k;
        while (x < n && y < m && a[x0 + x] === b[y0 + y]) { x++; y++; }
        v.set(k, x);
        if (x < n || y < m) continue;
        const pairs = [];
        let px = n, py = m;
        for (let distance = d; distance >= 0; distance--) {
          const prior = trace[distance], diagonal = px - py;
          const pk = (diagonal === -distance || (diagonal !== distance && (prior.get(diagonal - 1) ?? -1) < (prior.get(diagonal + 1) ?? -1))) ? diagonal + 1 : diagonal - 1;
          const previousX = prior.get(pk) ?? 0, previousY = previousX - pk;
          while (px > previousX && py > previousY) { pairs.push([x0 + --px, y0 + --py]); }
          px = previousX; py = previousY;
        }
        return pairs.reverse();
      }
    }
    return null;
  }

  function uniqueTokens(s, lo, hi) {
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
    const left = uniqueTokens(a, x0, ax), right = uniqueTokens(b, y0, by);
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

  function stripSplitSurrogates(a, b, matches) {
    const high = code => code >= 0xD800 && code <= 0xDBFF;
    const low = code => code >= 0xDC00 && code <= 0xDFFF;
    return matches.flatMap(match => {
      let {a: x, b: y, length} = match;
      if ((low(a.charCodeAt(x)) && high(a.charCodeAt(x - 1))) || (low(b.charCodeAt(y)) && high(b.charCodeAt(y - 1)))) { x++; y++; length--; }
      if ((high(a.charCodeAt(x + length - 1)) && low(a.charCodeAt(x + length))) || (high(b.charCodeAt(y + length - 1)) && low(b.charCodeAt(y + length)))) length--;
      return length > 0 ? [{a: x, b: y, length}] : [];
    });
  }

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
        const pairs = myersSearch(a, b, x0, y0, n, m);
        if (pairs) {
          pairs.forEach(pair => add(pair[0], pair[1], 1));
        } else {
          const anchors = patienceAnchors(a, b, x0, ax, y0, by);
          if (anchors.length && depth < 5) {
            let x = x0, y = y0;
            for (const anchor of anchors) {
              segment(x, anchor.a, y, anchor.b, depth + 1);
              add(anchor.a, anchor.b, anchor.length);
              x = anchor.a + anchor.length; y = anchor.b + anchor.length;
            }
            segment(x, ax, y, by, depth + 1);
          } else {
            complete = false;
          }
        }
      }
      add(x1 - suffix, y1 - suffix, suffix);
    }
    segment(0, a.length, 0, b.length);
    return {matches: stripSplitSurrogates(a, b, result), complete};
  }

  globalThis.MarginsAnnotationAlignment = align;
})();
