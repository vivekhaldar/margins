// Agent run comment thread rendering for the annotation card.
(() => {
  'use strict';
  const asArray = (value) => (Array.isArray(value) ? value : []);
  const text = (value) => (value == null ? '' : String(value));
  const trim = (value) => text(value).trim();

  function threadStatus(thread) {
    const msgs = asArray(thread?.messages);
    const last = msgs[msgs.length - 1];
    const working = msgs.some((m) => m.status === 'working');
    const failed = !working && last?.status === 'failed';
    const pending = !working && msgs.some((m) => m.status === 'pending' && m.changes > 0);
    const reviewed = !working && !pending && msgs.some((m) => m.status === 'reviewed');
    const cloud = msgs.some((m) => m.cloud || m.cloudTask);
    const label = working ? 'Working' : failed ? 'Failed' : pending ? 'Pending review' : reviewed ? 'Reviewed' : 'Done';
    return { working, failed, pending, cloud, label, last };
  }

  function renderListItem(thread, h) {
    const st = threadStatus(thread);
    const msgs = asArray(thread.messages);
    const first = msgs[0] || {};
    const el = h.button('', () => h.showAgentThread(thread.id), 'annotation-list-item');
    const prefix = st.cloud ? 'Agent (Cloud)' : 'Agent';
    const label = h.node('span', 'annotation-list-label' + (st.working ? ' is-working' : ''), `${prefix} · ${st.label}`);
    el.append(label);
    el.append(h.node('span', '', h.shorten(first.text || first.summary || 'Agent run')));
    const turns = msgs.length > 1 ? `${msgs.length} turns` : '';
    const detail = [st.last?.provider || first.provider, turns, h.date(thread.updatedAt || thread.createdAt)].filter(Boolean).join(' · ');
    if (detail) el.append(h.node('span', 'annotation-list-detail', detail));
    return el;
  }

  function renderCloudTask(task, h) {
    const wrap = h.node('div', 'annotation-cloud');
    const meta = [task.backend, task.repo, task.baseRef, task.cloudState].filter(Boolean).join(' · ');
    if (meta) wrap.append(h.node('p', 'annotation-hint', meta));
    const links = h.node('div', 'annotation-actions');
    if (trim(task.htmlURL)) links.append(h.button('Open task ↗', () => window.MarginsAgentThreads?.openURL(task.htmlURL)));
    if (trim(task.pullRequestURL)) links.append(h.button('Open PR ↗', () => window.MarginsAgentThreads?.openURL(task.pullRequestURL)));
    if (links.childNodes.length) wrap.append(links);
    return wrap;
  }

  function renderSteps(steps, h) {
    if (!steps.length) return null;
    const wrap = h.node('div', 'annotation-agent-steps');
    steps.forEach((step, index) => {
      const details = h.node('details', 'annotation-tool');
      details.dataset.stepId = text(step.id || index);
      const summary = h.node('summary');
      summary.append(h.node('span', 'annotation-tool-title', step.title || step.kind || 'Tool step'));
      if (step.status) summary.append(h.node('span', 'annotation-badge', text(step.status)));
      details.append(summary);
      if (trim(step.detail)) details.append(h.node('pre', '', text(step.detail)));
      wrap.append(details);
    });
    return wrap;
  }

  function renderAgentBody(m, h) {
    const box = h.node('div', 'annotation-message annotation-reply');
    const head = h.node('div', 'annotation-meta');
    head.append(h.node('strong', '', m.provider || 'Agent'));
    if (m.status) head.append(h.node('span', 'annotation-badge', m.status));
    box.append(head);

    if (m.status === 'working') {
      const act = m.waiting ? 'Waiting for permission — see the banner above' : (m.activity || 'Thinking…');
      box.append(h.node('p', 'annotation-preserve', act));
      const canStop = m.step && (!m.cloud || m.cloudTask?.backend === 'Amp');
      if (canStop) {
        const actions = h.node('div', 'annotation-actions');
        actions.append(h.button('Stop', () => window.MarginsAgentThreads?.stopStep(m.step)));
        box.append(actions);
      }
    } else if (m.status === 'failed') {
      box.append(h.node('p', 'annotation-preserve', m.error || 'Something went wrong.'));
    } else {
      const bodyText = trim(m.reply) || trim(m.summary) || (!(m.files || []).length ? 'No changes needed.' : '');
      if (bodyText) box.append(h.node('p', 'annotation-preserve', bodyText));
      if (trim(m.summary) && trim(m.reply) && trim(m.summary) !== trim(m.reply)) {
        box.append(h.node('p', 'annotation-hint', m.summary));
      }
      asArray(m.notes).filter(Boolean).forEach((note) => box.append(h.node('p', 'annotation-hint', note)));
      const files = asArray(m.files);
      if (files.length) box.append(h.node('p', 'annotation-hint', `Changed files: ${files.join(', ')}`));
      if (m.changes > 0) {
        const actions = h.node('div', 'annotation-actions');
        actions.append(h.button(`Review ${m.changes} change${m.changes === 1 ? '' : 's'} ↓`, () => window.margins?.revealStep(m.step)));
        box.append(actions);
      }
    }
    if (m.cloudTask) box.append(renderCloudTask(m.cloudTask, h));
    const stepList = renderSteps(asArray(m.steps), h);
    if (stepList) box.append(stepList);
    return box;
  }

  function renderThread(thread, h) {
    if (!thread) { h.paragraph('This agent thread is no longer available.'); return; }
    const st = threadStatus(thread);
    const meta = h.node('div', 'annotation-meta');
    meta.append(h.node('span', 'annotation-badge' + (st.working ? ' is-working' : ''), st.label));
    if (st.last?.provider) meta.append(h.node('span', '', st.last.provider));
    if (thread.createdAt) meta.append(h.node('time', '', h.date(thread.createdAt)));
    h.content.append(meta);

    if (trim(thread.quote)) h.quote(thread.quote);
    for (const m of asArray(thread.messages)) {
      const promptBox = h.node('div', 'annotation-message');
      const head = h.node('div', 'annotation-meta');
      head.append(h.node('strong', '', 'You'));
      if (m.createdAt) head.append(h.node('time', '', h.date(m.createdAt)));
      promptBox.append(head, h.node('p', 'annotation-preserve', m.text || ''));
      h.content.append(promptBox, renderAgentBody(m, h));
    }

    const canAnchor = window.MarginsAgentThreads?.hasAnchor(thread);
    if (canAnchor && !h.readOnly) {
      const actions = h.node('div', 'annotation-actions annotation-thread-actions');
      actions.append(h.button('Open in margin thread', () => { h.close(false); window.MarginsAgentThreads?.openThread(thread.id); }));
      h.content.append(actions);
    }
    if (!h.readOnly && !st.working) {
      h.formEditor({
        label: 'Follow up',
        placeholder: 'Reply to this agent thread…',
        rows: 2,
        save: 'Send',
        cancel: () => h.close(),
        submit: (body) => {
          window.MarginsAgentThreads?.sendToThread(thread.id, body);
          h.renderCard();
          h.announce('Sent to agent.');
        },
      });
    }
  }

  window.MarginsAnnotationAgentUI = { threadStatus, renderListItem, renderThread };
})();
