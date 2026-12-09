// Inline sync conflict cards rendered over unresolved conflicting blocks without
// ever embedding conflict markup into saved document HTML.
(() => {
  'use strict';

  function escapeHTML(text) {
    return String(text || '')
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;');
  }

  function renderDiffSpans(spans) {
    if (!Array.isArray(spans) || !spans.length) return '';
    return spans.map((span) => {
      const safe = escapeHTML(span.text || '');
      if (span.kind === 'removed') return `<span class="cd-del">${safe}</span>`;
      if (span.kind === 'added') return `<span class="cd-add">${safe}</span>`;
      return safe;
    }).join('');
  }

  function unhideTargets(targets) {
    targets.forEach((target) => {
      target.classList.remove('conflict-hidden');
      delete target.dataset.conflictId;
      if (!target.className) target.removeAttribute('class');
    });
  }

  function focusEditableBlock(doc, el) {
    if (!el) return;
    requestAnimationFrame(() => {
      doc.focus();
      const range = document.createRange();
      range.selectNodeContents(el);
      const sel = getSelection();
      sel.removeAllRanges();
      sel.addRange(range);
    });
  }

  function applyRemoteChoice(ctx, hunk, card, targets) {
    const nodes = hunk.remoteHTML ? ctx.blocksFrom(ctx.sanitize(hunk.remoteHTML)) : [];
    if (targets.length) {
      if (nodes.length) targets[0].replaceWith(...nodes);
      else targets[0].remove();
      for (let i = 1; i < targets.length; i += 1) targets[i].remove();
    } else {
      nodes.forEach((n) => ctx.doc.insertBefore(n, card));
    }
  }

  function applyBothChoice(ctx, hunk, card, targets) {
    const remoteNodes = hunk.remoteHTML ? ctx.blocksFrom(ctx.sanitize(hunk.remoteHTML)) : [];
    if (!targets.length) {
      remoteNodes.forEach((n) => ctx.doc.insertBefore(n, card));
      return;
    }
    unhideTargets(targets);
    let after = targets[targets.length - 1];
    remoteNodes.forEach((n) => { after.after(n); after = n; });
  }

  function applyEditChoice(ctx, hunk, card, targets) {
    let focusEl = targets[0] || null;
    if (targets.length) {
      unhideTargets(targets);
    } else if (hunk.remoteHTML) {
      const nodes = ctx.blocksFrom(ctx.sanitize(hunk.remoteHTML));
      nodes.forEach((n) => ctx.doc.insertBefore(n, card));
      focusEl = nodes[0] || null;
    }
    focusEditableBlock(ctx.doc, focusEl);
  }

  function applyChoiceToDOM(ctx, hunk, action, card, targets) {
    if (action === 'mine') unhideTargets(targets);
    else if (action === 'remote') applyRemoteChoice(ctx, hunk, card, targets);
    else if (action === 'both') applyBothChoice(ctx, hunk, card, targets);
    else if (action === 'edit') applyEditChoice(ctx, hunk, card, targets);
    card.remove();
  }

  function clearConflictCards(doc) {
    doc.querySelectorAll('.conflict-card').forEach((card) => card.remove());
    unhideTargets([...doc.querySelectorAll('.conflict-hidden')]);
  }

  function findTargetBlocks(doc, conflictId) {
    return [...doc.children].filter(
      (el) => el.dataset.conflictId === conflictId && !el.classList.contains('conflict-card'),
    );
  }

  function normalizedBlockText(html) {
    const tmp = document.createElement('div');
    tmp.innerHTML = html || '';
    if (tmp.children.length > 0) {
      return [...tmp.children]
        .map((el) => (el.textContent || '').replace(/\s+/g, ' ').trim())
        .join(' ')
        .trim();
    }
    return (tmp.textContent || '').replace(/\s+/g, ' ').trim();
  }

  function resolveCardIndex(blocks, hunk) {
    const clamped = Math.max(0, Math.min(hunk.blockIndex || 0, blocks.length));
    if (!hunk.localHTML || !blocks.length) return clamped;
    const expected = normalizedBlockText(hunk.localHTML);
    if (!expected) return clamped;
    const count = Math.max(1, hunk.localBlockCount || 1);
    const sliceText = (start) => blocks.slice(start, start + count)
      .map((el) => (el.textContent || '').replace(/\s+/g, ' ').trim())
      .join(' ').trim();
    if (clamped < blocks.length && sliceText(clamped) === expected) return clamped;
    let best = -1;
    let bestDist = Infinity;
    for (let i = 0; i <= blocks.length - count; i += 1) {
      if (sliceText(i) === expected) {
        const dist = Math.abs(i - clamped);
        if (dist < bestDist) { best = i; bestDist = dist; }
      }
    }
    return best >= 0 ? best : clamped;
  }

  function computeRemainingIndices(doc, activeHunks) {
    const blocks = [...doc.children].filter((el) => !el.classList.contains('conflict-card'));
    const indices = {};
    for (const hunk of activeHunks) {
      const targets = findTargetBlocks(doc, hunk.id);
      if (targets.length) {
        const pos = blocks.indexOf(targets[0]);
        if (pos >= 0) { indices[hunk.id] = pos; continue; }
      }
      const card = doc.querySelector(`.conflict-card[data-conflict-id="${CSS.escape(hunk.id)}"]`);
      if (card) {
        let countBefore = 0;
        for (let el = doc.firstElementChild; el && el !== card; el = el.nextElementSibling) {
          if (!el.classList.contains('conflict-card')) countBefore += 1;
        }
        indices[hunk.id] = countBefore;
      }
    }
    return indices;
  }

  function buildCard(ctx, state, hunk, index, total, onAction) {
    const card = document.createElement('div');
    card.className = 'conflict-card';
    card.contentEditable = 'false';
    card.dataset.conflictId = hunk.id;

    const localBody = hunk.localHTML
      ? ctx.sanitize(hunk.localHTML)
      : '<div class="conflict-empty">Deleted on this Mac</div>';
    const remoteBody = hunk.remoteHTML
      ? ctx.sanitize(hunk.remoteHTML)
      : '<div class="conflict-empty">Deleted on Drive</div>';
    const diffHTML = renderDiffSpans(hunk.wordDiffMetadata);
    const agentBtn = state.allowAgentMerge
      ? '<button type="button" class="agent" data-cact="agent">Merge with Agent</button>'
      : '';

    card.innerHTML =
      `<div class="conflict-head">` +
        `<span class="conflict-head-title"><span class="conflict-badge">Conflict ${index + 1} of ${total}</span> Overlapping edit with Drive</span>` +
      `</div>` +
      `<div class="conflict-panes">` +
        `<div class="conflict-pane"><div class="conflict-pane-label">Yours (this Mac)</div><div class="conflict-pane-body">${localBody}</div></div>` +
        `<div class="conflict-pane"><div class="conflict-pane-label">${escapeHTML(state.remoteLabel)}</div><div class="conflict-pane-body">${remoteBody}</div></div>` +
      `</div>` +
      (diffHTML ? `<div class="conflict-diff"><div class="conflict-diff-label">Word diff (Yours → Remote)</div>${diffHTML}</div>` : '') +
      `<div class="conflict-actions">` +
        `<button type="button" class="primary" data-cact="mine">Keep Mine</button>` +
        `<button type="button" data-cact="remote">Keep Remote</button>` +
        `<button type="button" data-cact="both">Keep Both</button>` +
        `<button type="button" data-cact="edit">Edit</button>` +
        agentBtn +
      `</div>`;

    card.addEventListener('click', (event) => {
      const btn = event.target.closest('button[data-cact]');
      if (!btn) return;
      event.preventDefault();
      event.stopPropagation();
      onAction(hunk, btn.dataset.cact);
    });
    return card;
  }

  function highlightCurrentCard(doc, state, scroll) {
    doc.querySelectorAll('.conflict-card').forEach((c) => c.classList.remove('conflict-cur'));
    if (state.currentIdx < 0 || state.currentIdx >= state.activeHunks.length) return;
    const id = state.activeHunks[state.currentIdx].id;
    const cur = doc.querySelector(`.conflict-card[data-conflict-id="${CSS.escape(id)}"]`);
    if (!cur) return;
    cur.classList.add('conflict-cur');
    if (scroll) cur.scrollIntoView({ block: 'center', behavior: 'smooth' });
  }

  function create(ctx) {
    const { doc, post, normalize, currentHTML, getAnnotations } = ctx;
    const state = { activeHunks: [], currentIdx: -1, remoteLabel: 'Remote (Drive)', allowAgentMerge: false };

    function resolveOne(conflictId, action, notify) {
      const idx = state.activeHunks.findIndex((h) => h.id === conflictId);
      if (idx === -1) return false;
      const hunk = state.activeHunks[idx];
      const card = doc.querySelector(`.conflict-card[data-conflict-id="${CSS.escape(conflictId)}"]`);
      if (card) applyChoiceToDOM(ctx, hunk, action, card, findTargetBlocks(doc, conflictId));
      state.activeHunks.splice(idx, 1);
      state.currentIdx = state.activeHunks.length ? Math.min(state.currentIdx, state.activeHunks.length - 1) : -1;
      normalize();
      getAnnotations()?.sync({ silent: true });
      highlightCurrentCard(doc, state, false);
      if (notify) {
        post('conflictResolved', {
          conflictId, action, remainingIds: state.activeHunks.map((h) => h.id),
          remainingIndices: computeRemainingIndices(doc, state.activeHunks),
          html: currentHTML(), annotations: getAnnotations()?.snapshot(),
        });
      }
      return true;
    }

    function handleCardAction(hunk, act) {
      if (act === 'agent') {
        const targetEl = findTargetBlocks(doc, hunk.id)[0] || null;
        post('mergeConflictWithAgent', { conflictId: hunk.id, blockId: targetEl?.dataset.bid || '', hunk });
        return;
      }
      resolveOne(hunk.id, act, true);
    }

    function setConflicts(hunks, remoteTimestamp, canMergeWithAgent) {
      clearConflictCards(doc);
      state.activeHunks = Array.isArray(hunks) ? hunks.slice() : [];
      state.remoteLabel = remoteTimestamp ? `Remote (Drive · ${remoteTimestamp})` : 'Remote (Drive)';
      state.allowAgentMerge = !!canMergeWithAgent;
      state.currentIdx = state.activeHunks.length ? 0 : -1;
      if (!state.activeHunks.length) return;

      const blocks = [...doc.children].filter((el) => !el.classList.contains('conflict-card'));
      const placed = state.activeHunks.map((hunk, i) => ({ hunk, i, idx: resolveCardIndex(blocks, hunk) }))
        .sort((a, b) => b.idx - a.idx);
      for (const { hunk, i, idx } of placed) {
        const card = buildCard(ctx, state, hunk, i, state.activeHunks.length, handleCardAction);
        const count = hunk.localHTML ? Math.max(1, hunk.localBlockCount || 1) : 0;
        const targets = count > 0 ? blocks.slice(idx, idx + count) : [];
        if (targets.length) {
          targets.forEach((el) => { el.classList.add('conflict-hidden'); el.dataset.conflictId = hunk.id; });
          doc.insertBefore(card, targets[0]);
        } else {
          doc.insertBefore(card, blocks[idx] || null);
        }
      }
      highlightCurrentCard(doc, state, false);
    }

    function resolveAll(choice) {
      const ids = state.activeHunks.map((h) => h.id);
      if (!ids.length) return;
      ids.forEach((id) => resolveOne(id, choice, false));
      post('conflictResolved', {
        conflictId: ids[ids.length - 1], action: choice === 'remote' ? 'all-remote' : 'all-mine',
        remainingIds: [], remainingIndices: {}, html: currentHTML(), annotations: getAnnotations()?.snapshot(),
      });
    }

    function navigate(delta) {
      if (!state.activeHunks.length) return;
      state.currentIdx = (state.currentIdx + delta + state.activeHunks.length) % state.activeHunks.length;
      highlightCurrentCard(doc, state, true);
    }

    return {
      api: { setConflicts, navigateConflict: navigate, resolveConflict: (id, action) => resolveOne(id, action, true), resolveAllConflicts: resolveAll },
      clearCards: () => clearConflictCards(doc),
    };
  }

  window.MarginsConflicts = { create };
})();
