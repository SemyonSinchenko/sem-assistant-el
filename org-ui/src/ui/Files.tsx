// File list drawer and the rendered file view.

import { useEffect, useMemo, useState } from 'react';
import { fileColor, isReadOnly } from '../config';
import { bodyText, type Headline, type OrgFile } from '../org/parse';
import { load, save } from '../store/persist';
import { navigate } from '../store/route';
import { useStore } from '../store/store';
import { Keyword, PlanningChips, Priority, Tags } from './Chips';
import { Icon } from './Icons';
import { Inline, OrgBody } from './OrgRender';

export function FileList() {
  const { files, cache, config, route, refreshList, setDrawer, filesError } = useStore();
  const current = route.view === 'files' ? route.path ?? config.inbox.path : null;
  return (
    <nav className="drawer" aria-label="Files">
      <div className="dh">
        <span>Files</span>
        <button className="ib sm" onClick={() => void refreshList()} aria-label="Refresh list">
          <Icon name="refresh" size={16} />
        </button>
      </div>
      {files.map((f) => (
        <button
          key={f}
          className={'file' + (f === current ? ' on' : '')}
          onClick={() => {
            if (innerWidth <= 760) setDrawer(false);
            navigate({ view: 'files', path: f });
          }}
        >
          <span className="dot" style={{ ['--c' as string]: fileColor(config, f) }} />
          <span className="fname">{f}</span>
          {cache[f] && <span className="n">{cache[f].org.headlines.length}</span>}
        </button>
      ))}
      {!files.length && <div className="dnote">{filesError ? 'Error: ' + filesError : 'Loading…'}</div>}
    </nav>
  );
}

function foldKey(path: string) {
  return 'fold:' + path;
}

export function FileView({ path }: { path: string }) {
  const { cache, loadFile, loading, errors, config, highlight } = useStore();
  const entry = cache[path];
  const [folded, setFolded] = useState<Set<number>>(() => new Set(load<number[]>(foldKey(path), [])));
  const [open, setOpen] = useState<Set<number>>(new Set());
  const [hideDone, setHideDone] = useState(() => load<boolean>('hideDone', false));

  useEffect(() => {
    void loadFile(path, true);
    setFolded(new Set(load<number[]>(foldKey(path), [])));
    setOpen(new Set());
  }, [path, loadFile]);

  // open and reveal the headline requested via highlight (capture, "open in file")
  useEffect(() => {
    if (!entry || !highlight || highlight.path !== path) return;
    setOpen((o) => new Set(o).add(highlight.line));
    requestAnimationFrame(() => document.getElementById(`hl-${highlight.line}`)?.scrollIntoView({ block: 'center' }));
  }, [entry, highlight, path]);

  const persistFold = (s: Set<number>) => {
    setFolded(s);
    save(foldKey(path), s.size ? [...s] : null);
  };

  const org = entry?.org;
  const { rows, hiddenDone } = useMemo(() => {
    if (!org) return { rows: [], hiddenDone: 0 };
    const out: Headline[] = [];
    let hidden = 0;
    let hideBelow = Infinity;
    for (const h of org.headlines) {
      if (h.level > hideBelow) continue;
      hideBelow = Infinity;
      const done = !!h.keyword && org.todo.done.includes(h.keyword);
      const wanted = highlight?.path === path && highlight.line === h.line;
      if (hideDone && done && !wanted) {
        // a DONE entry is hidden together with its subtree
        hidden++;
        hideBelow = h.level;
        continue;
      }
      if (folded.has(h.line)) hideBelow = h.level;
      out.push(h);
    }
    return { rows: out, hiddenDone: hidden };
  }, [org, folded, hideDone, highlight, path]);

  const ro = isReadOnly(config, path);
  const isInbox = path === config.inbox.path;

  return (
    <div className="page">
      <div className="fh">
        <div>
          <h1>{path}</h1>
          <div className="meta">
            {org ? `${org.headlines.length} headlines` : loading[path] ? 'Loading…' : ''}
            {hiddenDone > 0 && ` · ${hiddenDone} DONE hidden`}
            {ro && ' · read-only'}
            {errors[path] && <span className="errt"> · {errors[path]}</span>}
          </div>
        </div>
        <div className="fa">
          <button className="btn sm" onClick={() => org && persistFold(new Set(org.headlines.filter((h) => h.subtreeEnd > h.bodyEnd).map((h) => h.line)))}>
            Collapse all
          </button>
          <button className="btn sm" onClick={() => persistFold(new Set())}>
            Expand all
          </button>
          <button
            className={'btn sm' + (hideDone ? ' on' : '')}
            aria-pressed={hideDone}
            onClick={() => {
              setHideDone(!hideDone);
              save('hideDone', !hideDone || null);
            }}
          >
            Hide DONE
          </button>
          <button className="btn sm" onClick={() => void loadFile(path, true)} aria-label="Refresh">
            <Icon name="refresh" size={15} />
          </button>
        </div>
      </div>
      {isInbox && <div className="hint">Raw entries, processed automatically every ~30 min.</div>}
      {org &&
        rows.map((h) => (
          <HeadlineRow
            key={h.line}
            h={h}
            org={org}
            path={path}
            readOnly={ro}
            folded={folded.has(h.line)}
            open={open.has(h.line)}
            fresh={highlight?.path === path && highlight.line === h.line}
            onFold={() => {
              const s = new Set(folded);
              if (s.has(h.line)) s.delete(h.line);
              else s.add(h.line);
              persistFold(s);
            }}
            onToggle={() => {
              const s = new Set(open);
              if (s.has(h.line)) s.delete(h.line);
              else s.add(h.line);
              setOpen(s);
            }}
          />
        ))}
      {org && !org.headlines.length && <div className="empty">No headlines</div>}
    </div>
  );
}

function HeadlineRow(props: {
  h: Headline;
  org: OrgFile;
  path: string;
  readOnly: boolean;
  folded: boolean;
  open: boolean;
  fresh: boolean;
  onFold: () => void;
  onToggle: () => void;
}) {
  const { h, org, path, readOnly, folded, open, fresh } = props;
  const kids = h.subtreeEnd > h.bodyEnd;
  const body = bodyText(org, h);
  const done = !!h.keyword && org.todo.done.includes(h.keyword);
  return (
    <div className={`hl${h.level === 1 ? ' l1' : ''}${fresh ? ' new' : ''}`} id={`hl-${h.line}`} style={{ ['--lv' as string]: h.level - 1 }}>
      {kids ? (
        <button className="caret" onClick={props.onFold} aria-label={folded ? 'Expand branch' : 'Collapse branch'}>
          {folded ? '▸' : '▾'}
        </button>
      ) : (
        <span className="caret leaf" aria-hidden="true">
          •
        </span>
      )}
      <div className="hm" onClick={props.onToggle}>
        <div className="ht">
          <Keyword kw={h.keyword} file={org} />
          <Priority p={h.priority} />
          <span className={'tt' + (done ? ' done' : '')}>{h.title ? <Inline text={h.title} /> : <i className="mut">untitled</i>}</span>
          <Tags h={h} />
          {!open && body.trim() && <span className="more">…</span>}
        </div>
        <PlanningChips h={h} file={org} />
        {open && body.trim() && <OrgBody text={body} />}
      </div>
      {!readOnly ? (
        <button className="ed" onClick={() => navigate({ view: 'edit', path, line: h.line })}>
          Edit
        </button>
      ) : (
        <span />
      )}
    </div>
  );
}
