/* KINGDOM DARTS LEAGUE 拡張: 試合開始 / レーティング / 運営
   既存の index.html の CSS クラス（panel, primary, tabs, match, note, stats）のみを使用。 */
(function () {
  'use strict';
  const C = window.KDL_CONFIG || {};
  if (!window.supabase || !C.supabaseUrl || !C.supabaseKey) { console.warn('[KDL] Supabase client unavailable'); return; }
  const sb = window.supabase.createClient(C.supabaseUrl, C.supabaseKey, { auth: { persistSession: true, autoRefreshToken: true } });

  const NA = '計算方式未設定';
  const ADMIN_TABS = ['シーズン', '登録レーティング', '試合形式', '種目', '成績項目', '試合修正', '変更履歴'];
  const STATUS = { draft: '準備中', active: '開催中', closed: '終了' };
  const MY_PAGES = ['試合開始', '個人成績', '運営'];
  const DB_PAGES = ['ホーム', '順位表', 'チーム'];

  const db = { loaded: false, ready: false, error: '', teams: [], players: [], seasons: [], formats: [], formatGames: [], gameTypes: [], statFields: [], methods: [], matches: [], standings: [], ratings: [], history: [] };
  const auth = { checked: false, user: null, admin: false };
  const ui = { busy: false, msg: '', lastPage: null, seasonId: '', start: { fixture: '', formatId: '' }, match: null, summaryId: null, playerId: null, adminTab: ADMIN_TABS[0], fmtDraft: null, fmtSel: '', correct: null, audit: null };

  const S = v => (v == null ? '' : String(v));
  const E = v => esc(S(v));
  const same = (a, b) => S(a) === S(b);
  const idv = v => (/^\d+$/.test(S(v)) ? Number(v) : v);
  const num = v => (v == null || v === '' || Number.isNaN(Number(v)) ? null : Number(v));
  const fmtR = v => (num(v) == null ? NA : Number(v).toFixed(2));
  const fmtD = (a, b) => (num(a) == null || num(b) == null ? NA : (Number(a) - Number(b) >= 0 ? '+' : '') + (Number(a) - Number(b)).toFixed(2));
  const normGroup = g => S(g).replace(/^GROUP\s*/i, '').trim();
  const teamName = id => db.teams.find(t => same(t.id, id))?.name ?? '-';
  const playerName = id => db.players.find(p => same(p.id, id))?.name ?? '-';
  const teamsIn = g => db.teams.filter(t => normGroup(t.group_name) === g);
  const playersOf = tid => db.players.filter(p => same(p.team_id, tid));
  const season = () => db.seasons.find(s => s.id === ui.seasonId) || db.seasons.find(s => s.status === 'active') || db.seasons[0] || null;
  const methodSet = () => db.methods.some(m => m.active);
  const statFields = () => db.statFields.filter(f => f.active);
  const dt = v => (v ? new Date(v).toLocaleString('ja-JP', { timeZone: 'Asia/Tokyo' }) : '-');
  const selAttr = (a, b) => (same(a, b) ? 'selected' : '');
  const panel = (title, body) => `<div class="panel"><h2>${title}</h2>${body}</div>`;

  /* ---------- データ取得 ---------- */
  async function q(p) { const { data, error } = await p; if (error) throw error; return data || []; }

  async function loadPublic() {
    try {
      const r = await Promise.all([
        q(sb.from('kdl_teams_v').select('*')),
        q(sb.from('kdl_players_v').select('*')),
        q(sb.from('seasons').select('*').order('created_at', { ascending: false })),
        q(sb.from('match_formats').select('*').order('created_at')),
        q(sb.from('format_games').select('*').order('game_no')),
        q(sb.from('game_types').select('*').order('sort')),
        q(sb.from('stat_fields').select('*').order('sort')),
        q(sb.from('rating_methods').select('key,label,active')),
        q(sb.from('kdl_matches_v').select('*').order('started_at', { ascending: false })),
        q(sb.from('kdl_standings_v').select('*')),
        q(sb.from('kdl_player_ratings_v').select('*')),
        q(sb.from('kdl_rating_history_v').select('*').order('match_day'))
      ]);
      const keys = ['teams', 'players', 'seasons', 'formats', 'formatGames', 'gameTypes', 'statFields', 'methods', 'matches', 'standings', 'ratings', 'history'];
      keys.forEach((k, i) => { db[k] = r[i]; });
      db.teams.sort((a, b) => S(a.id).localeCompare(S(b.id), undefined, { numeric: true }));
      db.ready = true; db.error = '';
    } catch (e) {
      db.ready = false; db.error = e.message || String(e);
    }
    db.loaded = true;
  }

  async function refreshAuth() {
    const { data } = await sb.auth.getUser();
    auth.user = data?.user || null;
    auth.admin = false;
    if (auth.user) {
      const { data: ok, error } = await sb.rpc('kdl_is_admin');
      auth.admin = !error && ok === true;
    }
    auth.checked = true;
  }

  async function rpc(fn, args) {
    const { data, error } = await sb.rpc(fn, args);
    if (error) throw new Error(error.message);
    return data;
  }

  async function reauth(pw) {
    if (!auth.user?.email) throw new Error('ログインしてください');
    if (!pw) throw new Error('パスワードを入力してください');
    const { error } = await sb.auth.signInWithPassword({ email: auth.user.email, password: pw });
    if (error) throw new Error('パスワードの再認証に失敗しました');
  }

  async function fetchMatch(id) {
    const [mrows, games, lineups, stats] = await Promise.all([
      q(sb.from('kdl_matches_v').select('*').eq('id', id)),
      q(sb.from('match_games').select('*').eq('match_id', id).order('game_no')),
      q(sb.from('match_lineups').select('*').eq('match_id', id)),
      q(sb.from('kdl_player_results_v').select('*').eq('match_id', id))
    ]);
    if (!mrows[0]) throw new Error('試合が見つかりません');
    return { m: mrows[0], games: games.map(g => ({ ...g, home_players: g.home_players || [], away_players: g.away_players || [] })), lineups, stats: Object.fromEntries(stats.map(s => [S(s.player_id), { ...(s.stats || {}) }])) };
  }

  function dbFixtures(g) {
    const a = teamsIn(g).map(t => t.id), out = [];
    if (a.length % 2) a.push(null);
    for (let r = 0; r < a.length - 1; r++) {
      for (let i = 0; i < a.length / 2; i++) {
        const h = a[i], b = a[a.length - 1 - i];
        if (h !== null && b !== null) out.push({ round: r + 1, h, a: b });
      }
      a.splice(1, 0, a.pop());
    }
    return out;
  }

  /* ---------- 既存画面との接続 ---------- */
  const baseStandings = standings;
  // eslint-disable-next-line no-global-assign
  standings = function () {
    const s = season();
    if (!db.ready || !db.teams.length || !s) return baseStandings();
    const rows = db.standings.filter(r => r.season_id === s.id);
    return teamsIn(group).map(t => {
      const r = rows.find(x => same(x.team_id, t.id));
      return { id: t.id, name: t.name, group: normGroup(t.group_name), w: Number(r?.w || 0), l: Number(r?.l || 0) };
    }).sort((a, b) => b.w - a.w || a.l - b.l || S(a.id).localeCompare(S(b.id), undefined, { numeric: true }));
  };

  pages.splice(pages.indexOf('個人成績'), 0, '試合開始');
  pages.push('運営');
  const baseRender = render;
  // eslint-disable-next-line no-global-assign
  render = function () {
    if (ui.lastPage !== page) { ui.msg = ''; ui.lastPage = page; }
    baseRender();
    if (page === '試合開始') renderMatchPage();
    else if (page === '個人成績') renderPlayersPage();
    else if (page === '運営') renderAdminPage();
  };
  const rerender = () => { if (MY_PAGES.includes(page) || DB_PAGES.includes(page)) render(); };

  const banner = () => (ui.msg ? `<div class="panel hero" role="status"><p>${E(ui.msg)}</p></div>` : '');
  const notReady = () => panel('データベース未接続', `<p>データベース拡張は未適用です。運営の承認後に適用されます。</p>${db.error ? `<p class="note">${E(db.error)}</p>` : ''}`);
  const seasonSelect = () => `<label>シーズン</label><select data-kdl-change="season">${db.seasons.map(s => `<option value="${E(s.id)}" ${selAttr(s.id, season()?.id)}>${E(s.name)}（${STATUS[s.status] || s.status}）</option>`).join('')}</select>`;

  /* ---------- 試合入力（共通部品） ---------- */
  function tallyOf(games) {
    let h = 0, a = 0;
    for (const g of games) { if (g.winner === 'home') h += g.points; if (g.winner === 'away') a += g.points; }
    return { h, a };
  }

  function playerSelects(d, g, side, prefix) {
    const opts = d.lineups.filter(l => l.side === side);
    const cur = g[side + '_players'] || [];
    let out = '';
    for (let i = 0; i < g.players_per_side; i++) {
      out += `<select aria-label="${side === 'home' ? 'HOME' : 'AWAY'} 選手${i + 1}" data-kdl-change="${prefix}gp" data-game="${g.game_no}" data-side="${side}" data-idx="${i}"><option value="">未選択</option>${opts.map(l => `<option value="${E(l.player_id)}" ${selAttr(cur[i], l.player_id)}>${E(playerName(l.player_id))}</option>`).join('')}</select> `;
    }
    return out;
  }

  function gamesHtml(d, prefix) {
    const home = teamName(d.m.home_team_id), away = teamName(d.m.away_team_id);
    return d.games.map(g => `<div class="panel"><small>GAME ${g.game_no}${g.game_type_name ? '・' + E(g.game_type_name) : ''}・${g.players_per_side}人・${g.points}点</small>${g.label ? `<h2>${E(g.label)}</h2>` : ''}
      <label>HOME：${E(home)}</label>${playerSelects(d, g, 'home', prefix)}
      <label>AWAY：${E(away)}</label>${playerSelects(d, g, 'away', prefix)}
      <label>勝者</label><div class="tabs"><button type="button" data-kdl-act="${prefix}winner" data-game="${g.game_no}" data-side="home" class="${g.winner === 'home' ? 'active' : ''}" aria-pressed="${g.winner === 'home'}">${E(home)}</button><button type="button" data-kdl-act="${prefix}winner" data-game="${g.game_no}" data-side="away" class="${g.winner === 'away' ? 'active' : ''}" aria-pressed="${g.winner === 'away'}">${E(away)}</button></div></div>`).join('');
  }

  function statsHtml(d, prefix) {
    const fields = statFields();
    if (!fields.length) return panel('試合成績', '<p class="note">成績項目が未登録です（運営画面の「成績項目」で追加できます）。</p>');
    const rows = d.lineups.slice().sort((a, b) => (a.side > b.side ? -1 : 1)).map(l => `<tr><td>${E(playerName(l.player_id))}<br><small>${l.side === 'home' ? 'HOME' : 'AWAY'}</small></td>${fields.map(f => `<td><input type="number" inputmode="decimal" step="any" style="width:90px" aria-label="${E(playerName(l.player_id))} ${E(f.label)}" data-kdl-change="${prefix}stat" data-player="${E(l.player_id)}" data-key="${E(f.key)}" value="${E(d.stats[S(l.player_id)]?.[f.key] ?? '')}"></td>`).join('')}</tr>`).join('');
    return panel('試合成績', `<div style="overflow:auto"><table><tr><th>選手</th>${fields.map(f => `<th>${E(f.label)}</th>`).join('')}</tr>${rows}</table></div>`);
  }

  function scoreHtml(d) {
    const t = tallyOf(d.games);
    return `<div class="panel hero"><small>${E(d.m.format_name || '')}</small><div class="match"><b>${E(teamName(d.m.home_team_id))}</b><span class="stats"><strong>${t.h} − ${t.a}</strong></span><b>${E(teamName(d.m.away_team_id))}</b></div></div>`;
  }

  /* ---------- 試合開始画面 ---------- */
  function renderMatchPage() {
    let html = banner();
    if (!db.loaded) { main.innerHTML = html + panel('試合開始', '<p>読み込み中…</p>'); return; }
    if (!db.ready) { main.innerHTML = html + notReady(); return; }
    if (ui.summaryId) html += summaryHtml(ui.summaryId);
    else if (ui.match && ui.match.m.status === 'in_progress') html += scoreHtml(ui.match) + gamesHtml(ui.match, '') + statsHtml(ui.match, '') + panel('試合終了', `<p class="note">全ゲームの勝敗入力後に確定できます。確定後は編集がロックされ、順位表に反映されます。</p><div class="tabs"><button type="button" data-kdl-act="back">一覧へ戻る</button><button type="button" class="primary" data-kdl-act="finalize">試合終了</button></div>`);
    else html += auth.admin ? startHtml() : panel('試合開始', `<p>試合結果の入力は運営アカウントのみ利用できます。</p><p class="note">チーム側のログイン方式は今後決定します。</p><button type="button" data-page="運営">運営ログインへ</button>`);
    html += matchListHtml();
    main.innerHTML = html;
  }

  function startHtml() {
    const s = season();
    const formats = db.formats.filter(f => f.active);
    if (!s) return panel('試合開始', '<p>シーズンが未登録です。運営画面の「シーズン」で作成してください。</p>');
    if (!formats.length) return panel('試合開始', '<p>試合形式が未登録です。運営画面の「試合形式」で作成してください。</p>');
    const fx = dbFixtures(group);
    if (!fx.some(v => v.h + '|' + v.a === ui.start.fixture)) ui.start.fixture = '';
    let teamsBlock = '';
    if (ui.start.fixture) {
      const [h, a] = ui.start.fixture.split('|');
      const side = (label, name, tid) => `<label>${label}：${E(teamName(tid))} 出場選手</label>${playersOf(tid).map(p => `<label style="margin:6px 0"><input type="checkbox" name="${name}" value="${E(p.id)}" checked> ${E(p.name)}</label>`).join('') || '<p class="note">選手が登録されていません</p>'}`;
      teamsBlock = `<div class="panel"><div class="match"><b>${E(teamName(h))}</b><span>VS</span><b>${E(teamName(a))}</b></div></div>${side('HOME', 'home', h)}${side('AWAY', 'away', a)}`;
    }
    return `<div class="panel"><h2>試合開始</h2><p class="note">シーズン：${E(s.name)}</p>${tabs()}<form data-kdl="start">
      <label for="kdl-fx">対戦カード</label><select id="kdl-fx" name="fixture" data-kdl-change="fixture"><option value="">選択してください</option>${fx.map(v => `<option value="${E(v.h + '|' + v.a)}" ${selAttr(ui.start.fixture, v.h + '|' + v.a)}>第${v.round}節 ${E(teamName(v.h))} vs ${E(teamName(v.a))}</option>`).join('')}</select>
      <label for="kdl-fmt">試合形式</label><select id="kdl-fmt" name="format" data-kdl-change="start-format">${formats.map(f => `<option value="${E(f.id)}" ${selAttr(ui.start.formatId, f.id)}>${E(f.name)}（${db.formatGames.filter(g => g.format_id === f.id && g.active).length}ゲーム）</option>`).join('')}</select>
      ${teamsBlock}<p><button class="primary" ${ui.start.fixture ? '' : 'disabled'}>試合開始</button></p></form></div>`;
  }

  function matchListHtml() {
    const s = season();
    const list = db.matches.filter(m => !s || m.season_id === s.id);
    if (!list.length) return '';
    return panel('試合一覧', list.map(m => `<div class="match" style="padding:8px 0;border-bottom:1px solid #eee"><span>${E(teamName(m.home_team_id))} ${m.home_score ?? 0} − ${m.away_score ?? 0} ${E(teamName(m.away_team_id))}<br><small>${m.status === 'finalized' ? '確定 ' + dt(m.finalized_at) : '進行中'}</small></span>${m.status === 'in_progress' ? (auth.admin ? `<button type="button" data-kdl-act="resume" data-id="${E(m.id)}">再開</button>` : '<small>進行中</small>') : `<button type="button" data-kdl-act="summary" data-id="${E(m.id)}">結果</button>`}</div>`).join(''));
  }

  function summaryHtml(id) {
    const m = db.matches.find(x => same(x.id, id));
    if (!m) return panel('試合結果', '<p>試合が見つかりません。</p>');
    const rows = db.history.filter(h => same(h.match_id, id));
    const body = rows.map(h => {
      const r = db.ratings.find(x => x.season_id === h.season_id && same(x.player_id, h.player_id)) || {};
      return `<tr><td>${E(playerName(h.player_id))}</td><td>${fmtR(h.day_avg)}</td><td>${fmtR(r.cumulative)}</td><td>${num(r.registered) == null ? '未登録' : Number(r.registered).toFixed(2)}</td><td>${fmtD(r.cumulative, r.registered)}</td></tr>`;
    }).join('');
    return `<div class="panel hero"><small>試合結果（確定済み）</small><div class="match"><b>${E(teamName(m.home_team_id))}</b><span class="stats"><strong>${m.home_score} − ${m.away_score}</strong></span><b>${E(teamName(m.away_team_id))}</b></div><p class="note">確定 ${dt(m.finalized_at)}・編集ロック中</p></div>
      ${panel('レーティング', `${methodSet() ? '' : `<p class="note">レーティング計算方式が未設定のため、成績の入力値のみ保存しています。</p>`}<div style="overflow:auto"><table><tr><th>選手</th><th>当日平均</th><th>通算</th><th>登録</th><th>差</th></tr>${body}</table></div><p><button type="button" data-kdl-act="back">一覧へ戻る</button></p>`)}`;
  }

  /* ---------- 個人成績 ---------- */
  function trendSvg(points, registered) {
    const v = points.filter(p => num(p.value) != null);
    if (!v.length) return `<p class="note">${NA}のため推移はまだ表示できません。</p>`;
    const W = 320, H = 150, P = 28;
    const vals = v.map(p => Number(p.value)).concat(num(registered) != null ? [Number(registered)] : []);
    const min = Math.min(...vals), max = Math.max(...vals), span = max - min || 1;
    const x = i => P + (v.length === 1 ? (W - 2 * P) / 2 : (i * (W - 2 * P)) / (v.length - 1));
    const y = val => H - P - ((val - min) / span) * (H - 2 * P);
    const pts = v.map((p, i) => `${x(i).toFixed(1)},${y(Number(p.value)).toFixed(1)}`).join(' ');
    const reg = num(registered) != null ? `<line x1="${P}" x2="${W - P}" y1="${y(Number(registered)).toFixed(1)}" y2="${y(Number(registered)).toFixed(1)}" stroke="#687587" stroke-dasharray="4 4"/><text x="${W - P}" y="${(y(Number(registered)) - 4).toFixed(1)}" text-anchor="end" font-size="10" fill="#687587">登録 ${Number(registered).toFixed(2)}</text>` : '';
    return `<svg viewBox="0 0 ${W} ${H}" width="100%" role="img" aria-label="平均レーティング推移"><line x1="${P}" x2="${W - P}" y1="${H - P}" y2="${H - P}" stroke="#e1e5eb"/>${reg}<polyline points="${pts}" fill="none" stroke="#192b42" stroke-width="2"/>${v.map((p, i) => `<circle cx="${x(i).toFixed(1)}" cy="${y(Number(p.value)).toFixed(1)}" r="3.5" fill="#ad904b"><title>${E(p.label)} ${Number(p.value).toFixed(2)}</title></circle>`).join('')}<text x="${P}" y="${H - 8}" font-size="10" fill="#687587">${E(v[0].label)}</text><text x="${W - P}" y="${H - 8}" text-anchor="end" font-size="10" fill="#687587">${E(v[v.length - 1].label)}</text></svg>`;
  }

  function renderPlayersPage() {
    let html = banner();
    if (!db.loaded) { main.innerHTML = html + panel('個人成績', '<p>読み込み中…</p>'); return; }
    if (!db.ready || !db.seasons.length) {
      main.innerHTML = html + panel('個人成績', '<p>選手登録・種目別成績は次期実装予定です。</p>') + (db.ready ? '' : notReady());
      return;
    }
    const s = season();
    const rat = pid => db.ratings.find(r => r.season_id === s.id && same(r.player_id, pid)) || {};
    if (ui.playerId) {
      const r = rat(ui.playerId);
      const days = [];
      for (const h of db.history.filter(h => h.season_id === s.id && same(h.player_id, ui.playerId))) {
        if (!days.some(d => d.label === h.match_day)) days.push({ label: h.match_day, value: h.day_avg });
      }
      html += panel(E(playerName(ui.playerId)), `<div class="stats"><div><strong>${num(r.registered) == null ? '-' : Number(r.registered).toFixed(2)}</strong><small>登録</small></div><div><strong>${num(r.cumulative) == null ? '-' : Number(r.cumulative).toFixed(2)}</strong><small>通算</small></div><div><strong>${num(r.cumulative) == null || num(r.registered) == null ? '-' : fmtD(r.cumulative, r.registered)}</strong><small>差</small></div></div><p class="note">${E(teamName(db.players.find(p => same(p.id, ui.playerId))?.team_id))}・出場 ${r.matches || 0} 試合${r.locked ? '・登録レーティング固定済み' : ''}</p><h2>シーズン中の平均レーティング推移</h2>${trendSvg(days, r.registered)}<p><button type="button" data-kdl-act="player" data-id="">一覧へ戻る</button></p>`);
    }
    html += `<div class="panel"><h2>個人成績</h2>${seasonSelect()}${methodSet() ? '' : `<p class="note">レーティング計算方式は未設定です。通算・差分は設定後に表示されます。</p>`}${tabs()}</div>`;
    html += teamsIn(group).map(t => panel(E(t.name), `<table><tr><th>選手</th><th>登録</th><th>通算</th><th>差</th></tr>${playersOf(t.id).map(p => { const r = rat(p.id); return `<tr><td><button type="button" data-kdl-act="player" data-id="${E(p.id)}">${E(p.name)}</button></td><td>${num(r.registered) == null ? '-' : Number(r.registered).toFixed(2)}</td><td>${num(r.cumulative) == null ? '-' : Number(r.cumulative).toFixed(2)}</td><td>${num(r.cumulative) == null || num(r.registered) == null ? '-' : fmtD(r.cumulative, r.registered)}</td></tr>`; }).join('')}</table>`)).join('');
    main.innerHTML = html;
  }

  /* ---------- 運営 ---------- */
  const sensitive = (label = '変更内容を確定') => `<label>変更理由（必須）</label><textarea name="reason" required maxlength="500" rows="3" style="width:100%;font:inherit;padding:10px;border:1px solid #d8dde4;border-radius:6px"></textarea><label>パスワード（再認証）</label><input type="password" name="password" required autocomplete="current-password" style="width:100%"><p><button class="primary">${label}</button></p>`;

  function renderAdminPage() {
    let html = banner();
    if (!auth.checked) { main.innerHTML = html + panel('運営', '<p>確認中…</p>'); return; }
    if (!auth.user) {
      main.innerHTML = html + panel('運営ログイン', `<p class="note">運営専用です。チーム代表者のログインは今後追加予定です。</p><form data-kdl="login"><label for="kdl-email">メールアドレス</label><input id="kdl-email" type="email" name="email" required autocomplete="username" style="width:100%"><label for="kdl-pw">パスワード</label><input id="kdl-pw" type="password" name="password" required autocomplete="current-password" style="width:100%"><p><button class="primary">ログイン</button></p></form>`);
      return;
    }
    if (!auth.admin) {
      main.innerHTML = html + panel('運営', `<p>${E(auth.user.email)} でログイン中</p><p>このアカウントには運営権限がありません。</p><button type="button" data-kdl-act="logout">ログアウト</button>`) + (db.ready ? '' : notReady());
      return;
    }
    html += `<div class="panel"><div class="match"><span><small>運営</small><br>${E(auth.user.email)}</span><button type="button" data-kdl-act="logout">ログアウト</button></div><div class="tabs" style="flex-wrap:wrap;margin-top:12px">${ADMIN_TABS.map(t => `<button type="button" data-kdl-act="admin-tab" data-tab="${t}" class="${t === ui.adminTab ? 'active' : ''}">${t}</button>`).join('')}</div></div>`;
    if (!db.ready) { main.innerHTML = html + notReady(); return; }
    const sections = { 'シーズン': adminSeasons, '登録レーティング': adminRatings, '試合形式': adminFormats, '種目': adminGameTypes, '成績項目': adminStatFields, '試合修正': adminCorrect, '変更履歴': adminAudit };
    main.innerHTML = html + sections[ui.adminTab]();
  }

  function seasonForm(s) {
    const st = s?.status || 'draft';
    return `<form data-kdl="season"><input type="hidden" name="id" value="${E(s?.id)}"><label>シーズン名</label><input name="name" required maxlength="100" value="${E(s?.name)}" style="width:100%"><label>開始日 / 終了日</label><input type="date" name="starts_on" value="${E(s?.starts_on)}"> <input type="date" name="ends_on" value="${E(s?.ends_on)}"><label>状態</label><select name="status">${Object.entries(STATUS).map(([k, v]) => `<option value="${k}" ${selAttr(st, k)}>${v}</option>`).join('')}</select><p><button class="primary">${s ? '保存' : '作成'}</button></p></form>`;
  }

  function adminSeasons() {
    return panel('シーズン作成', seasonForm(null)) + db.seasons.map(s => panel(E(s.name), `<p class="note">登録レーティング：${s.rating_locked_at ? '固定済み（' + dt(s.rating_locked_at) + '）' : '未固定'}</p>${seasonForm(s)}${s.rating_locked_at ? '' : `<button type="button" data-kdl-act="lock" data-id="${E(s.id)}">シーズン開始（登録レーティングを固定）</button>`}`)).join('');
  }

  function adminRatings() {
    const s = season();
    if (!s) return panel('登録レーティング', '<p>先にシーズンを作成してください。</p>');
    const locked = !!s.rating_locked_at;
    const rows = teamsIn(group).map(t => `<tr><th colspan="2">${E(t.name)}</th></tr>${playersOf(t.id).map(p => { const r = db.ratings.find(x => x.season_id === s.id && same(x.player_id, p.id)); return `<tr><td>${E(p.name)}</td><td><input type="number" inputmode="decimal" step="0.01" min="0" name="r_${E(p.id)}" data-orig="${E(r?.registered)}" value="${E(r?.registered)}" style="width:110px" aria-label="${E(p.name)} 登録レーティング"></td></tr>`; }).join('')}`).join('');
    return `<div class="panel"><h2>登録レーティング</h2>${seasonSelect()}<p class="note">${locked ? '固定済みです。変更には変更理由とパスワード再認証が必要で、変更履歴に記録されます。' : '未固定です。シーズン開始時に「シーズン」タブから固定してください。'}</p>${tabs()}<form data-kdl="ratings"><table>${rows}</table>${locked ? sensitive('変更を確定') : '<p><button class="primary">保存</button></p>'}</form></div>`;
  }

  function adminFormats() {
    if (!ui.fmtDraft) {
      const f = db.formats.find(x => x.id === ui.fmtSel);
      ui.fmtDraft = f ? { id: f.id, name: f.name, description: f.description || '', active: f.active, games: db.formatGames.filter(g => g.format_id === f.id && g.active).sort((a, b) => a.game_no - b.game_no).map(g => ({ id: g.id, label: g.label || '', game_type_id: g.game_type_id || '', players_per_side: g.players_per_side, points: g.points })) } : { id: '', name: '', description: '', active: true, games: [] };
    }
    const d = ui.fmtDraft;
    const types = db.gameTypes.filter(t => t.active || d.games.some(g => g.game_type_id === t.id));
    const gameRows = d.games.map((g, i) => `<div class="panel"><div class="match"><b>GAME ${i + 1}</b><span><button type="button" data-kdl-act="fg-up" data-idx="${i}" aria-label="上へ" ${i === 0 ? 'disabled' : ''}>↑</button> <button type="button" data-kdl-act="fg-down" data-idx="${i}" aria-label="下へ" ${i === d.games.length - 1 ? 'disabled' : ''}>↓</button> <button type="button" data-kdl-act="fg-del" data-idx="${i}">削除</button></span></div>
      <label>名称</label><input maxlength="50" value="${E(g.label)}" data-kdl-change="fg" data-idx="${i}" data-field="label" style="width:100%">
      <label>種目</label><select data-kdl-change="fg" data-idx="${i}" data-field="game_type_id"><option value="">未設定</option>${types.map(t => `<option value="${E(t.id)}" ${selAttr(g.game_type_id, t.id)}>${E(t.name)}</option>`).join('')}</select>
      <label>1チームの人数 / 勝ち点</label><input type="number" min="1" max="8" value="${E(g.players_per_side)}" data-kdl-change="fg" data-idx="${i}" data-field="players_per_side" style="width:80px"> 人 <input type="number" min="0" max="99" value="${E(g.points)}" data-kdl-change="fg" data-idx="${i}" data-field="points" style="width:80px"> 点</div>`).join('');
    return `<div class="panel"><h2>試合形式</h2><label>編集する形式</label><select data-kdl-change="fmt-sel"><option value="">新規作成</option>${db.formats.map(f => `<option value="${E(f.id)}" ${selAttr(ui.fmtSel, f.id)}>${E(f.name)}${f.active ? '' : '（無効）'}</option>`).join('')}</select><p class="note">開始済みの試合は開始時点の形式で保持されるため、変更しても過去の試合には影響しません。削除したゲームは無効化として保存されます。</p>
      <form data-kdl="format"><label>形式名</label><input name="name" required maxlength="100" value="${E(d.name)}" data-kdl-change="fmt-field" data-field="name" style="width:100%"><label>説明</label><input name="description" maxlength="300" value="${E(d.description)}" data-kdl-change="fmt-field" data-field="description" style="width:100%"><label><input type="checkbox" name="active" ${d.active ? 'checked' : ''} data-kdl-change="fmt-field" data-field="active"> 有効（試合開始で選択可能）</label>
      ${gameRows || '<p class="note">ゲームがありません。</p>'}<p><button type="button" data-kdl-act="fg-add">ゲームを追加</button></p><p><button class="primary">形式を保存</button></p></form></div>`;
  }

  function simpleEditor(kind, title, items, fields) {
    const form = it => `<form data-kdl="${kind}"><input type="hidden" name="id" value="${E(it?.id ?? '')}">${fields.map(f => f.type === 'check' ? `<label><input type="checkbox" name="${f.name}" ${(it ? it[f.name] : true) ? 'checked' : ''}> ${f.label}</label>` : `<label>${f.label}</label><input name="${f.name}" ${f.type === 'number' ? 'type="number"' : ''} ${f.required ? 'required' : ''} ${f.readonlyExisting && it ? 'readonly' : ''} ${f.pattern ? `pattern="${f.pattern}"` : ''} maxlength="${f.max || 100}" value="${E(it?.[f.name] ?? (f.type === 'number' ? 0 : ''))}" style="width:100%">`).join('')}<p><button class="primary">${it ? '保存' : '追加'}</button></p></form>`;
    return panel(title + 'の追加', form(null)) + items.map(it => panel(E(it.name || it.label) + (it.active ? '' : '（無効）'), form(it))).join('');
  }

  const adminGameTypes = () => simpleEditor('gt', '種目', db.gameTypes, [{ name: 'name', label: '種目名', required: true, max: 50 }, { name: 'description', label: '説明', max: 200 }, { name: 'sort', label: '表示順', type: 'number' }, { name: 'active', label: '有効', type: 'check' }]);
  const adminStatFields = () => `<div class="panel"><p class="note">試合ごとに入力する成績項目です。レーティング計算式は未設定で、入力値のみ保存されます。キーは半角英小文字・数字・_ です。</p></div>` + simpleEditor('sf', '成績項目', db.statFields, [{ name: 'key', label: 'キー（例: ppd）', required: true, max: 31, pattern: '[a-z][a-z0-9_]{0,30}', readonlyExisting: true }, { name: 'label', label: '表示名', required: true, max: 30 }, { name: 'sort', label: '表示順', type: 'number' }, { name: 'active', label: '有効', type: 'check' }]);

  function adminCorrect() {
    const fin = db.matches.filter(m => m.status === 'finalized');
    let html = `<div class="panel"><h2>確定済み試合の修正</h2><p class="note">修正には変更理由とパスワード再認証が必要です。変更前後の値は変更履歴に自動で記録されます。</p><label>試合</label><select data-kdl-change="corr-sel"><option value="">選択してください</option>${fin.map(m => `<option value="${E(m.id)}" ${selAttr(ui.correct?.m.id, m.id)}>${E(teamName(m.home_team_id))} ${m.home_score}−${m.away_score} ${E(teamName(m.away_team_id))}（${dt(m.finalized_at)}）</option>`).join('')}</select></div>`;
    if (ui.correct) html += scoreHtml(ui.correct) + gamesHtml(ui.correct, 'c-') + statsHtml(ui.correct, 'c-') + panel('修正の確定', `<form data-kdl="correct">${sensitive('修正を確定')}</form>`);
    return html;
  }

  function diffList(o, n) {
    const keys = [...new Set([...Object.keys(o || {}), ...Object.keys(n || {})])].filter(k => !/updated_at$/.test(k));
    const j = v => (v === undefined || v === null ? '-' : typeof v === 'object' ? JSON.stringify(v) : String(v));
    const changed = keys.filter(k => JSON.stringify(o?.[k] ?? null) !== JSON.stringify(n?.[k] ?? null));
    return changed.length ? `<table>${changed.map(k => `<tr><td>${E(k)}</td><td>${E(j(o?.[k]))}</td><td>→ ${E(j(n?.[k]))}</td></tr>`).join('')}</table>` : '';
  }

  function adminAudit() {
    if (!ui.audit) { loadAudit().then(render).catch(showErr); return panel('変更履歴', '<p>読み込み中…</p>'); }
    return `<div class="panel"><h2>変更履歴</h2><p class="note">閲覧専用です。変更履歴の編集・削除はデータベース側で禁止されています。最新100件を表示します。</p><button type="button" data-kdl-act="audit-reload">更新</button></div>` + (ui.audit.length ? ui.audit.map(a => `<div class="panel"><small>${dt(a.changed_at)}・${E(a.changed_by_email || 'システム')}</small><div><b>${E(a.table_name)}</b> ${E(a.action)}${a.kind === 'correction' ? '（運営修正）' : ''} <span class="note">ID ${E(a.record_id)}</span></div><p>理由：${E(a.reason || '-')}</p><div style="overflow:auto">${diffList(a.old_data, a.new_data)}</div></div>`).join('') : panel('変更履歴', '<p>履歴はまだありません。</p>'));
  }

  async function loadAudit() {
    ui.audit = await q(sb.from('audit_logs').select('*').order('changed_at', { ascending: false }).limit(100));
  }

  /* ---------- イベント ---------- */
  function showErr(err) {
    const m = err?.message || String(err);
    ui.msg = 'エラー：' + m;
    alert(ui.msg);
    render();
  }
  async function guarded(fn) {
    if (ui.busy) return;
    ui.busy = true;
    try { await fn(); } catch (err) { showErr(err); } finally { ui.busy = false; }
  }
  const findGame = (d, no) => d.games.find(g => g.game_no === Number(no));
  const payloadPlayers = arr => (arr || []).filter(v => v !== null && v !== '').map(idv);

  async function saveGame(g) {
    await rpc('kdl_save_game', { p_match: idv(ui.match.m.id), p_game_no: g.game_no, p_winner: g.winner || null, p_home_players: payloadPlayers(g.home_players), p_away_players: payloadPlayers(g.away_players) });
  }

  document.addEventListener('click', e => {
    const b = e.target.closest('[data-kdl-act]');
    if (!b) return;
    const act = b.dataset.kdlAct;
    guarded(async () => {
      if (act === 'logout') { await sb.auth.signOut(); await refreshAuth(); ui.msg = 'ログアウトしました'; render(); }
      else if (act === 'admin-tab') { ui.adminTab = b.dataset.tab; ui.msg = ''; if (b.dataset.tab === '変更履歴') ui.audit = null; render(); }
      else if (act === 'audit-reload') { await loadAudit(); render(); }
      else if (act === 'player') { ui.playerId = b.dataset.id || null; render(); window.scrollTo(0, 0); }
      else if (act === 'back') { ui.match = null; ui.summaryId = null; render(); }
      else if (act === 'summary') { ui.summaryId = b.dataset.id; ui.match = null; render(); window.scrollTo(0, 0); }
      else if (act === 'resume') { ui.match = await fetchMatch(b.dataset.id); ui.summaryId = null; render(); window.scrollTo(0, 0); }
      else if (act === 'winner' || act === 'c-winner') {
        const d = act === 'winner' ? ui.match : ui.correct;
        const g = findGame(d, b.dataset.game);
        const prev = g.winner;
        g.winner = act === 'winner' && g.winner === b.dataset.side ? null : b.dataset.side;
        if (act === 'winner') { try { await saveGame(g); } catch (err) { g.winner = prev; throw err; } }
        render();
      }
      else if (act === 'finalize') {
        if (ui.match.games.some(g => !g.winner)) throw new Error('勝敗が未入力のゲームがあります');
        const t = tallyOf(ui.match.games);
        if (!confirm(`${teamName(ui.match.m.home_team_id)} ${t.h} − ${t.a} ${teamName(ui.match.m.away_team_id)}\nこの内容で試合を確定します。確定後は編集できません。`)) return;
        const id = ui.match.m.id;
        await rpc('kdl_finalize_match', { p_match: idv(id) });
        await loadPublic();
        ui.match = null; ui.summaryId = id; ui.msg = '試合を確定しました。順位表に反映されています。';
        render(); window.scrollTo(0, 0);
      }
      else if (act === 'lock') {
        const s = db.seasons.find(x => x.id === b.dataset.id);
        if (!confirm(`「${s.name}」を開始し、登録レーティングを固定します。固定後の変更は理由と再認証が必要です。よろしいですか？`)) return;
        await rpc('kdl_lock_season_ratings', { p_season: s.id });
        await loadPublic(); ui.msg = '登録レーティングを固定しました'; render();
      }
      else if (act === 'fg-add') { ui.fmtDraft.games.push({ id: '', label: '', game_type_id: '', players_per_side: 1, points: 1 }); render(); }
      else if (act === 'fg-del') { ui.fmtDraft.games.splice(Number(b.dataset.idx), 1); render(); }
      else if (act === 'fg-up' || act === 'fg-down') {
        const i = Number(b.dataset.idx), j = act === 'fg-up' ? i - 1 : i + 1, gs = ui.fmtDraft.games;
        if (j >= 0 && j < gs.length) [gs[i], gs[j]] = [gs[j], gs[i]];
        render();
      }
    });
  });

  document.addEventListener('change', e => {
    const el = e.target.closest('[data-kdl-change]');
    if (!el) return;
    const kind = el.dataset.kdlChange;
    // 入力欄の変更はフォーカスを保つため再描画しない
    if (kind === 'fg') { const g = ui.fmtDraft.games[Number(el.dataset.idx)]; g[el.dataset.field] = el.value; return; }
    if (kind === 'fmt-field') { ui.fmtDraft[el.dataset.field] = el.type === 'checkbox' ? el.checked : el.value; return; }
    if (kind === 'start-format') { ui.start.formatId = el.value; return; }
    if (kind === 'c-stat') { (ui.correct.stats[el.dataset.player] ||= {})[el.dataset.key] = el.value; return; }
    if (kind === 'c-gp') { const g = findGame(ui.correct, el.dataset.game); const arr = [...(g[el.dataset.side + '_players'] || [])]; arr[Number(el.dataset.idx)] = el.value || null; g[el.dataset.side + '_players'] = arr; return; }
    guarded(async () => {
      if (kind === 'season') { ui.seasonId = el.value; ui.playerId = null; render(); }
      else if (kind === 'fixture') { ui.start.fixture = el.value; const f = el.form?.elements.format; if (f) ui.start.formatId = f.value; render(); }
      else if (kind === 'fmt-sel') { ui.fmtSel = el.value; ui.fmtDraft = null; render(); }
      else if (kind === 'corr-sel') { ui.correct = el.value ? await fetchMatch(el.value) : null; render(); }
      else if (kind === 'gp') {
        const g = findGame(ui.match, el.dataset.game);
        const arr = [...(g[el.dataset.side + '_players'] || [])];
        arr[Number(el.dataset.idx)] = el.value || null;
        const prev = g[el.dataset.side + '_players'];
        g[el.dataset.side + '_players'] = arr;
        try { await saveGame(g); } catch (err) { g[el.dataset.side + '_players'] = prev; throw err; }
      }
      else if (kind === 'stat') {
        const pid = el.dataset.player;
        const st = { ...(ui.match.stats[pid] || {}), [el.dataset.key]: el.value };
        await rpc('kdl_save_player_stats', { p_match: idv(ui.match.m.id), p_player: idv(pid), p_stats: st });
        ui.match.stats[pid] = st;
      }
    });
  });

  // 既存の submit ハンドラ（保存しました alert）に届かないよう capture で処理
  window.addEventListener('submit', e => {
    const f = e.target;
    if (!f.dataset || !f.dataset.kdl) return;
    e.preventDefault();
    e.stopPropagation();
    const d = new FormData(f);
    const kind = f.dataset.kdl;
    guarded(async () => {
      if (kind === 'login') {
        const { error } = await sb.auth.signInWithPassword({ email: S(d.get('email')).trim(), password: S(d.get('password')) });
        if (error) throw new Error('ログインに失敗しました');
        await refreshAuth(); await loadPublic();
        ui.msg = auth.admin ? 'ログインしました' : 'このアカウントには運営権限がありません';
        render();
      }
      else if (kind === 'start') {
        const [h, a] = S(d.get('fixture')).split('|');
        const hp = d.getAll('home').map(idv), ap = d.getAll('away').map(idv);
        if (!hp.length || !ap.length) throw new Error('両チームの出場選手を選択してください');
        const id = await rpc('kdl_start_match', { p_season: season().id, p_format: S(d.get('format')), p_home: idv(h), p_away: idv(a), p_home_players: hp, p_away_players: ap });
        await loadPublic();
        ui.match = await fetchMatch(id); ui.start.fixture = ''; ui.msg = '試合を開始しました';
        render(); window.scrollTo(0, 0);
      }
      else if (kind === 'season') {
        await rpc('kdl_save_season', { p: { id: S(d.get('id')), name: S(d.get('name')), starts_on: S(d.get('starts_on')), ends_on: S(d.get('ends_on')), status: S(d.get('status')) } });
        await loadPublic(); ui.msg = 'シーズンを保存しました'; render();
      }
      else if (kind === 'ratings') {
        const s = season();
        const changes = [...f.querySelectorAll('input[name^="r_"]')].filter(i => i.value !== '' && i.value !== i.dataset.orig && Number(i.value) !== Number(i.dataset.orig || NaN));
        if (!changes.length) throw new Error('変更がありません');
        if (s.rating_locked_at) await reauth(S(d.get('password')));
        for (const i of changes) {
          await rpc('kdl_set_registered_rating', { p_season: s.id, p_player: idv(i.name.slice(2)), p_rating: Number(i.value), p_reason: S(d.get('reason')) });
        }
        await loadPublic(); ui.msg = `${changes.length}件の登録レーティングを保存しました`; render();
      }
      else if (kind === 'format') {
        const fd = ui.fmtDraft;
        const id = await rpc('kdl_save_format', { p: { id: fd.id, name: fd.name, description: fd.description, active: fd.active, games: fd.games.map(g => ({ id: g.id, label: g.label, game_type_id: g.game_type_id, players_per_side: Number(g.players_per_side), points: Number(g.points) })) } });
        await loadPublic(); ui.fmtSel = id; ui.fmtDraft = null; ui.msg = '試合形式を保存しました'; render();
      }
      else if (kind === 'gt') {
        await rpc('kdl_save_game_type', { p: { id: S(d.get('id')), name: S(d.get('name')), description: S(d.get('description')), sort: Number(d.get('sort') || 0), active: d.get('active') === 'on' } });
        await loadPublic(); ui.msg = '種目を保存しました'; render();
      }
      else if (kind === 'sf') {
        await rpc('kdl_save_stat_field', { p: { key: S(d.get('key')), label: S(d.get('label')), sort: Number(d.get('sort') || 0), active: d.get('active') === 'on' } });
        await loadPublic(); ui.msg = '成績項目を保存しました'; render();
      }
      else if (kind === 'correct') {
        const c = ui.correct;
        if (c.games.some(g => !g.winner)) throw new Error('勝敗が未入力のゲームがあります');
        await reauth(S(d.get('password')));
        await rpc('kdl_admin_correct_match', {
          p_match: idv(c.m.id),
          p_games: c.games.map(g => ({ game_no: g.game_no, winner: g.winner, home_players: payloadPlayers(g.home_players), away_players: payloadPlayers(g.away_players) })),
          p_stats: c.lineups.map(l => ({ player_id: idv(l.player_id), stats: c.stats[S(l.player_id)] || {} })),
          p_reason: S(d.get('reason'))
        });
        await loadPublic();
        ui.correct = await fetchMatch(c.m.id); ui.msg = '修正を確定しました（変更履歴に記録済み）'; render(); window.scrollTo(0, 0);
      }
    });
  }, true);

  window.addEventListener('hashchange', () => { if (location.hash === '#admin') { page = '運営'; render(); } });
  if (location.hash === '#admin') page = '運営';
  render();
  Promise.all([loadPublic(), refreshAuth()]).then(rerender, rerender);
})();
