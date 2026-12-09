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

  function create(ctx) {
    const { doc, post, sanitize, blocksFrom, normalize, currentHTML, getAnnotations } = ctx;
    let activeHunks = [];
    let currentIdx = -1;
    let remoteLabel = 'Remote (Drive)';
    let allowAgentMerge = false;

    function clearCards() {
      doc.querySelectorAll('.conflict-card').forEach((card) => card.remove());
      doc.querySelectorAll('.conflict-hidden').forEach((el) => {
        el.classList.remove('conflict-hidden');
        delete el.dataset.conflictId;
        if (!el.className) el.removeAttribute('class');
      });
    }

    function contentBlocks() {
      return [...doc.children].filter((el) => !el.classList.contains('conflict-card'));
    }

    function buildCard(hunk, index, total) {
      const card = document.createElement('div');
      card.className = 'conflict-card';
      card.contentEditable = 'false';
      card.dataset.conflictId = hunk.id;

      const localBody = hunk.localHTML
        ? sanitize(hunk.localHTML)
        : '<div class="conflict-empty">Deleted on this Mac</div>';
      const remoteBody = hunk.remoteHTML
        ? sanitize(hunk.remoteHTML)
        : '<div class="conflict-empty">Deleted on Drive</div>';
      const diffHTML = renderDiffSpans(hunk.wordDiffMetadata);

      const agentBtn = allowAgentMerge
        ? '<button type="button" class="agent" data-cact="agent">Merge with Agent</button>'
        : '';

      card.innerHTML =
        `<div class="conflict-head">` +
          `<span class="conflict-head-title"><span class="conflict-badge">Conflict ${index + 1} of ${total}</span> Overlapping edit with Drive</span>` +
        `</div>` +
        `<div class="conflict-panes">` +
          `<div class="conflict-pane"><div class="conflict-pane-label">Yours (this Mac)</div><div class="conflict-pane-body">${localBody}</div></div>` +
          `<div class="conflict-pane"><div class="conflict-pane-label">${escapeHTML(remoteLabel)}</div><div class="conflict-pane-body">${remoteBody}</div></div>` +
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
        const act = btn.dataset.cact;
        if (act === 'agent') {
          const targetEl = findTargetBlock(hunk.id);
          post('mergeConflictWithAgent', {
            conflictId: hunk.id,
            blockId: targetEl?.dataset.bid || '',
            hunk,
          });
          return;
        }
        resolveOne(hunk.id, act, true);
      });

      return card;
    }

    function findTargetBlock(conflictId) {
      return [...doc.children].find((el) => el.dataset.conflictId === conflictId && !el.classList.contains('conflict-card')) || null;
    }

    function setConflicts(hunks, remoteTimestamp, canMergeWithAgent) {
      clearCards();
      activeHunks = Array.isArray(hunks) ? hunks.slice() : [];
      remoteLabel = remoteTimestamp ? `Remote (Drive · ${remoteTimestamp})` : 'Remote (Drive)';
      allowAgentMerge = !!canMergeWithAgent;
      currentIdx = activeHunks.length ? 0 : -1;

      if (!activeHunks.length) return;

      const blocks = contentBlocks();
      const sorted = activeHunks.map((hunk, i) => ({ hunk, i }))
        .sort((a, b) => (b.hunk.blockIndex || 0) - (a.hunk.blockIndex || 0));

      for (const { hunk, i } of sorted) {
        const card = buildCard(hunk, i, activeHunks.length);
        const idx = Math.max(0, Math.min(hunk.blockIndex || 0, blocks.length));
        const target = hunk.localHTML ? blocks[idx] : null;
        if (target) {
          target.classList.add('conflict-hidden');
          target.dataset.conflictId = hunk.id;
          doc.insertBefore(card, target);
        } else {
          const ref = blocks[idx] || null;
          doc.insertBefore(card, ref);
        }
      }
      updateCurrentHighlight(false);
    }

    function applyChoiceToDOM(hunk, action, card, target) {
      if (action === 'mine') {
        if (target) {
          target.classList.remove('conflict-hidden');
          delete target.dataset.conflictId;
          if (!target.className) target.removeAttribute('class');
        }
      } else if (action === 'remote') {
        const nodes = hunk.remoteHTML ? blocksFrom(sanitize(hunk.remoteHTML)) : [];
        if (target) {
          if (nodes.length) target.replaceWith(...nodes);
          else target.remove();
        } else if (nodes.length) {
          nodes.forEach((n) => doc.insertBefore(n, card));
        }
      } else if (action === 'both') {
        const remoteNodes = hunk.remoteHTML ? blocksFrom(sanitize(hunk.remoteHTML)) : [];
        if (target) {
          target.classList.remove('conflict-hidden');
          delete target.dataset.conflictId;
          if (!target.className) target.removeAttribute('class');
          let after = target;
          remoteNodes.forEach((n) => { after.after(n); after = n; });
        } else {
          remoteNodes.forEach((n) => doc.insertBefore(n, card));
        }
      } else if (action === 'edit') {
        let focusEl = target;
        if (target) {
          target.classList.remove('conflict-hidden');
          delete target.dataset.conflictId;
          if (!target.className) target.removeAttribute('class');
        } else if (hunk.remoteHTML) {
          const nodes = blocksFrom(sanitize(hunk.remoteHTML));
          nodes.forEach((n) => doc.insertBefore(n, card));
          focusEl = nodes[0] || null;
        }
        if (focusEl) {
          requestAnimationFrame(() => {
            doc.focus();
            const range = document.createRange();
            range.selectNodeContents(focusEl);
            const sel = getSelection();
            sel.removeAllRanges();
            sel.addRange(range);
          });
        }
      }
      card.remove();
    }

    function resolveOne(conflictId, action, notify) {
      const idx = activeHunks.findIndex((h) => h.id === conflictId);
      if (idx === -1) return false;
      const hunk = activeHunks[idx];
      const card = doc.querySelector(`.conflict-card[data-conflict-id="${CSS.escape(conflictId)}"]`);
      const target = findTargetBlock(conflictId);
      if (card) applyChoiceToDOM(hunk, action, card, target);
      activeHunks.splice(idx, 1);
      if (!activeHunks.length) currentIdx = -1;
      else currentIdx = Math.min(currentIdx, activeHunks.length - 1);
      normalize();
      getAnnotations()?.sync({ silent: true });
      updateCurrentHighlight(false);
      if (notify) {
        post('conflictResolved', {
          conflictId,
          action,
          remainingIds: activeHunks.map((h) => h.id),
          html: currentHTML(),
          annotations: getAnnotations()?.snapshot(),
        });
      }
      return true;
    }

    function resolveAll(choice) {
      const ids = activeHunks.map((h) => h.id);
      if (!ids.length) return;
      for (const id of ids) {
        resolveOne(id, choice, false);
      }
      post('conflictResolved', {
        conflictId: ids[ids.length - 1],
        action: choice === 'remote' ? 'all-remote' : 'all-mine',
        remainingIds: [],
        html: currentHTML(),
        annotations: getAnnotations()?.snapshot(),
      });
    }

    function navigate(delta) {
      if (!activeHunks.length) return;
      currentIdx = (currentIdx + delta + activeHunks.length) % activeHunks.length;
      updateCurrentHighlight(true);
    }

    function updateCurrentHighlight(scroll) {
      const cards = [...doc.querySelectorAll('.conflict-card')];
      cards.forEach((c) => c.classList.remove('conflict-cur'));
      if (currentIdx < 0 || currentIdx >= activeHunks.length) return;
      const id = activeHunks[currentIdx].id;
      const cur = doc.querySelector(`.conflict-card[data-conflict-id="${CSS.escape(id)}"]`);
      if (!cur) return;
      cur.classList.add('conflict-cur');
      if (scroll) cur.scrollIntoView({ block: 'center', behavior: 'smooth' });
    }

    return {
      api: {
        setConflicts,
        navigateConflict: navigate,
        resolveConflict: (id, action) => resolveOne(id, action, true),
        resolveAllConflicts: resolveAll,
      },
      clearCards,
    };
  }

  window.MarginsConflicts = { create };
})();
