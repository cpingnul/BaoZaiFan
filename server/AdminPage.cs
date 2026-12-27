namespace Baozaifan.Server;

/// <summary>内置管理后台页面（GET /admin），Fluent 风格单页，调用 /api/admin/* 接口。</summary>
public static class AdminPage
{
    public const string Html = """
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>煲仔饭管理后台</title>
<style>
  * { box-sizing: border-box; }
  body { margin: 0; font-family: "Segoe UI", "Microsoft YaHei", sans-serif; background: #F3F3F3; color: #1A1A1A; }
  .bar { background: #F9F9F9; border-bottom: 1px solid #E0E0E0; padding: 14px 24px; display: flex; align-items: center; gap: 10px; }
  .bar .dot { width: 12px; height: 12px; border-radius: 50%; background: #0067C0; }
  .bar h1 { font-size: 17px; font-weight: 600; margin: 0; flex: 1; }
  .wrap { max-width: 1080px; margin: 0 auto; padding: 20px 24px 48px; }
  .card { background: #fff; border: 1px solid #E0E0E0; border-radius: 8px; padding: 16px 18px; margin-bottom: 16px; }
  .stats { display: grid; grid-template-columns: repeat(auto-fit, minmax(140px, 1fr)); gap: 12px; }
  .stat { border: 1px solid #E5E5E5; border-radius: 6px; padding: 12px 14px; background: #FAFAFA; }
  .stat .num { font-size: 24px; font-weight: 600; color: #0067C0; }
  .stat .lbl { font-size: 12px; color: #666; margin-top: 2px; }
  .row { display: flex; gap: 8px; align-items: center; }
  input[type=password], input[type=text] {
    border: 1px solid #D1D1D1; border-radius: 4px; padding: 8px 10px; font-size: 14px; outline: none; background: #fff;
  }
  input:focus { border-color: #0067C0; }
  button {
    border: 1px solid #D1D1D1; border-radius: 4px; background: #fff; color: #1A1A1A;
    padding: 7px 14px; font-size: 14px; cursor: pointer;
  }
  button:hover { background: #F0F0F0; }
  button.primary { background: #0067C0; border-color: #0067C0; color: #fff; }
  button.primary:hover { background: #005BA8; }
  button.danger { color: #C42B1C; border-color: #E5B5B0; }
  button.danger:hover { background: #FDF3F2; }
  table { width: 100%; border-collapse: collapse; font-size: 14px; }
  th, td { text-align: left; padding: 9px 8px; border-bottom: 1px solid #EDEDED; }
  th { color: #666; font-weight: 500; font-size: 12px; }
  .tag { display: inline-block; padding: 1px 8px; border-radius: 10px; font-size: 11px; }
  .tag.on { background: #DFF6DD; color: #107C10; }
  .tag.off { background: #EDEDED; color: #666; }
  .tag.ban { background: #FDE7E9; color: #C42B1C; }
  .msg { color: #C42B1C; font-size: 13px; margin-top: 8px; }
  .hidden { display: none; }
</style>
</head>
<body>
<div class="bar"><div class="dot"></div><h1>煲仔饭管理后台</h1><span id="who" style="font-size:12px;color:#666"></span></div>
<div class="wrap">
  <div class="card" id="loginCard">
    <div class="row">
      <input id="pwd" type="password" placeholder="管理员密码" style="flex:1;max-width:320px"
             onkeydown="if(event.key==='Enter')login()">
      <button class="primary" onclick="login()">登录</button>
    </div>
    <div class="msg" id="loginMsg"></div>
  </div>

  <div id="main" class="hidden">
    <div class="card">
      <div class="stats" id="stats"></div>
    </div>
    <div class="card">
      <div class="row" style="margin-bottom:12px">
        <input id="q" type="text" placeholder="搜索用户名 / 名字 / 煲仔饭号" style="flex:1"
               onkeydown="if(event.key==='Enter')loadUsers()">
        <button class="primary" onclick="loadUsers()">搜索</button>
        <button onclick="loadAll()">刷新</button>
      </div>
      <table>
        <thead><tr><th>ID</th><th>账号</th><th>名字</th><th>煲仔饭号</th><th>状态</th><th>注册时间</th><th>操作</th></tr></thead>
        <tbody id="users"></tbody>
      </table>
    </div>
  </div>
</div>
<script>
let token = sessionStorage.getItem('admin_token') || '';
if (token) { document.getElementById('loginCard').classList.add('hidden'); document.getElementById('main').classList.remove('hidden'); loadAll(); }
async function api(path, opts) {
  opts = opts || {};
  opts.headers = Object.assign({'Authorization': 'Bearer ' + token, 'Content-Type': 'application/json'}, opts.headers || {});
  const resp = await fetch(path, opts);
  const data = await resp.json().catch(() => ({}));
  if (resp.status === 401) { logout(); throw new Error(data.message || '登录已过期'); }
  if (!resp.ok) throw new Error(data.message || ('请求失败 ' + resp.status));
  return data;
}
function logout() {
  token = ''; sessionStorage.removeItem('admin_token');
  document.getElementById('loginCard').classList.remove('hidden');
  document.getElementById('main').classList.add('hidden');
}
async function login() {
  const password = document.getElementById('pwd').value;
  const msg = document.getElementById('loginMsg');
  try {
    const resp = await fetch('/api/admin/login', {method:'POST', headers:{'Content-Type':'application/json'}, body: JSON.stringify({password})});
    const data = await resp.json();
    if (!resp.ok) { msg.textContent = data.message || '登录失败'; return; }
    token = data.token; sessionStorage.setItem('admin_token', token);
    msg.textContent = '';
    document.getElementById('loginCard').classList.add('hidden');
    document.getElementById('main').classList.remove('hidden');
    loadAll();
  } catch (e) { msg.textContent = '无法连接服务器'; }
}
async function loadAll() { await Promise.all([loadStats(), loadUsers()]); }
async function loadStats() {
  try {
    const s = await api('/api/admin/stats');
    const items = [
      ['用户总数', s.users], ['今日新增', s.newUsersToday], ['当前在线', s.onlineUsers], ['已封禁', s.bannedUsers],
      ['单聊消息', s.messages], ['群消息', s.groupMessages], ['今日消息', s.messagesToday], ['群聊数', s.groups], ['文件数', s.files]
    ];
    document.getElementById('stats').innerHTML = items.map(([l, n]) =>
      '<div class="stat"><div class="num">' + (n ?? 0) + '</div><div class="lbl">' + l + '</div></div>').join('');
    document.getElementById('who').textContent = '已登录';
  } catch (e) { /* handled */ }
}
function fmtTime(ms) { const d = new Date(ms); return d.toLocaleString('zh-CN', {hour12:false}); }
function esc(s) { return String(s ?? '').replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c])); }
async function loadUsers() {
  const q = document.getElementById('q').value.trim();
  try {
    const list = await api('/api/admin/users?q=' + encodeURIComponent(q) + '&limit=100');
    const body = document.getElementById('users');
    if (!list.length) { body.innerHTML = '<tr><td colspan="7" style="color:#888">没有用户</td></tr>'; return; }
    body.innerHTML = list.map(u =>
      '<tr>' +
      '<td>' + u.id + '</td>' +
      '<td>' + esc(u.username) + '</td>' +
      '<td>' + esc(u.nickname) + '</td>' +
      '<td>' + esc(u.baozaifanId) + '</td>' +
      '<td>' + (u.online ? '<span class="tag on">在线</span> ' : '<span class="tag off">离线</span> ') +
      (u.banned ? '<span class="tag ban">已封禁</span>' : '') + '</td>' +
      '<td>' + fmtTime(u.createdAt) + '</td>' +
      '<td><button class="' + (u.banned ? '' : 'danger') + '" onclick="toggleBan(' + u.id + ',' + (u.banned ? 'false' : 'true') + ')">' +
      (u.banned ? '解封' : '封禁') + '</button></td>' +
      '</tr>').join('');
  } catch (e) { alert(e.message); }
}
async function toggleBan(id, banned) {
  if (banned && !confirm('确定封禁该用户吗？封禁后其登录状态会立即失效。')) return;
  try {
    await api('/api/admin/users/' + id + '/ban', {method:'POST', body: JSON.stringify({banned})});
    await loadAll();
  } catch (e) { alert(e.message); }
}
</script>
</body>
</html>
""";
}
