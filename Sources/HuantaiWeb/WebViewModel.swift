import Foundation

extension WebAssets {
    /// Pure metadata transforms shared by the page and synthetic-data JavaScriptCore tests.
    static let modelJavascript = #"""
        'use strict';
        var HuantaiViewModel = (() => {
          function dateValue(value) { if (!value) return null; const stamp = Date.parse(value); return Number.isFinite(stamp) ? stamp : null; }
          function metadataValue(session, key) { return String(session[key] || (key === 'machine' ? '未知设备' : '未知来源')); }
          function replyOrder(left, right) {
            const a = dateValue(left.lastAIReplyAt), b = dateValue(right.lastAIReplyAt);
            if (a !== null && b !== null && a !== b) return b - a;
            if (a !== null && b === null) return -1;
            if (a === null && b !== null) return 1;
            return String(left.id) < String(right.id) ? -1 : String(left.id) > String(right.id) ? 1 : 0;
          }
          function filterSessions(sessions, options = {}) {
            const query = String(options.query || '').trim().toLocaleLowerCase();
            const status = options.status || 'pending';
            return sessions.filter(session => (status === 'all' || (status === 'completed' ? Boolean(session.isCompleted) : !session.isCompleted)) && (!options.favoritesOnly || session.isFavorite) &&
              (!options.source || metadataValue(session,'source') === options.source) &&
              (!options.machine || metadataValue(session,'machine') === options.machine) && (!query ||
              String(session.title || '').toLocaleLowerCase().includes(query) || String(session.cwd || '').toLocaleLowerCase().includes(query)))
              .slice().sort((a,b) => options.sort === 'favorite' && Boolean(a.isFavorite) !== Boolean(b.isFavorite) ? Number(Boolean(b.isFavorite)) - Number(Boolean(a.isFavorite)) : replyOrder(a,b));
          }
          function availableValues(sessions, key) {
            return [...new Set(sessions.map(session => metadataValue(session,key)))].sort((a,b) => a.localeCompare(b,'zh-CN'));
          }
          function fullTimestamp(value) {
            const stamp = dateValue(value); if (stamp === null) return '暂无数据';
            const date = new Date(stamp); return `${date.toLocaleString('zh-CN',{hour12:false})} · ${date.toISOString()}`;
          }
          function resetCountdown(resetsAt, now = Date.now()) {
            const stamp = dateValue(resetsAt);
            if (stamp === null || !Number.isFinite(now)) return '重置时间未连接';
            const interval = stamp - now;
            if (interval <= 0) return '等待额度刷新';
            const seconds = Math.ceil(interval / 1000), days = Math.floor(seconds / 86400);
            const clock = [Math.floor(seconds % 86400 / 3600),Math.floor(seconds % 3600 / 60),seconds % 60].map(value => String(value).padStart(2,'0')).join(':');
            return `重置 ${days > 0 ? `${days}天 ` : ''}${clock}`;
          }
          function resetDate(resetsAt) {
            const stamp = dateValue(resetsAt);
            if (stamp === null) return '重置时间未连接';
            const date = new Date(stamp), weekday = ['周日','周一','周二','周三','周四','周五','周六'][date.getDay()];
            return `${date.getMonth()+1}-${date.getDate()}(${weekday})重置`;
          }
          function balanceValue(balance) {
            if (!balance) return null;
            if (balance.unlimited === true) return '不限量';
            const amount = balance.amount ?? balance.balance;
            if (!Number.isFinite(amount) || amount < 0) return null;
            const formatted = amount > 0 && amount < 1 ? '<1' : amount.toLocaleString('en-US', {maximumFractionDigits:0});
            return balance.unit ? `${formatted} ${balance.unit}` : formatted;
          }
          function resetCreditRows(track = {}) {
            const count = Number.isSafeInteger(track.resetCount) && track.resetCount >= 0 ? track.resetCount : null;
            const rows = [];
            if (count === null) return [];
            rows.push(`重置卡 ${count} 张`);
            if (count === 0) return rows;
            if (!Array.isArray(track.resetCredits)) return [...rows,'有效期暂未返回'];
            const credits = track.resetCredits.slice(0,count);
            credits.forEach((credit,index) => {
              const stamp = dateValue(credit.expiresAt);
              let expiry = '有效期未知';
              if (credit.expirationKnown === true && credit.expiresAt == null) expiry = '不过期';
              else if (credit.expirationKnown === true && stamp !== null) {
                const date = new Date(stamp), pad = value => String(value).padStart(2,'0');
                expiry = `${date.getFullYear()}-${pad(date.getMonth()+1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}到期`;
              }
              rows.push(`第${index+1}张 · ${expiry}`);
            });
            if (credits.length < count) rows.push(`另有 ${count - credits.length} 张，明细暂未返回`);
            return rows;
          }
          function validatedOpenURL(value, allowedSchemes = []) {
            if (typeof value !== 'string' || value.length > 4096 || /[\u0000-\u001f\u007f]/.test(value)) return null;
            try {
              const url = new URL(value);
              if (url.username || url.password || url.port || url.hash) return null;
              const scheme = url.protocol.replace(/:$/, '').toLowerCase();
              const blocked = new Set(['javascript','data','file','vbscript','blob']);
              if (blocked.has(scheme)) return null;
              if (Array.isArray(allowedSchemes) && allowedSchemes.includes(scheme)) {
                return url.href;
              }
              return null;
            } catch { return null; }
          }
          function usageConnectionRows(usage = {}) {
            const providers = Array.isArray(usage.providers) ? usage.providers : [];
            if (!providers.length) {
              return [['额度插件', '未连接任何额度插件']];
            }
            const rows = [];
            providers.forEach(provider => {
              const name = provider.name || provider.pluginID;
              rows.push([`${name} 状态`, provider.status || '未连接']);
              rows.push([`${name} 读取时间`, dateValue(provider.observedAt) === null ? '尚无读取记录' : fullTimestamp(provider.observedAt)]);
              const tracks = Array.isArray(provider.tracks) ? provider.tracks : [];
              if (tracks.length) {
                rows.push([`${name} 轨道`, tracks.map(t => t.name || t.id).join(' / ')]);
              }
            });
            rows.push(['参考预算', '用户自定参考节奏，非官方日限额']);
            return rows;
          }
          return {metadataValue,filterSessions,availableValues,fullTimestamp,usageConnectionRows,resetCountdown,resetDate,balanceValue,resetCreditRows,validatedOpenURL};
        })();
        """#
}
