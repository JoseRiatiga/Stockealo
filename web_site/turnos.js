// Stockealo · lo común del enlace del cliente (/v/) y del televisor (/tv/).
// Sin librerías y en JavaScript sencillo: muchos televisores traen un navegador viejo.
(function () {
  var API = 'https://evdwwmkafwjyfawsufjb.supabase.co/rest/v1/rpc/';
  var KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImV2ZHd3bWthZndqeWZhd3N1ZmpiIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTE3OTE0MTYsImV4cCI6MjEwNzM2NzQxNn0.frOJQKnpqXI-ssLtcRxtVgvrDPYeMVZ4grExaQwmeZQ';
  var T = {};

  // done(error, datos)
  T.rpc = function (name, body, done) {
    var x = new XMLHttpRequest(), over = false;
    function end(err, data) { if (!over) { over = true; done(err, data); } }
    x.open('POST', API + name, true);
    x.timeout = 12000;
    x.setRequestHeader('Content-Type', 'application/json');
    x.setRequestHeader('apikey', KEY);
    x.setRequestHeader('Authorization', 'Bearer ' + KEY);
    x.onload = function () {
      var data = null;
      try { data = JSON.parse(x.responseText); } catch (e) {}
      if (x.status >= 200 && x.status < 300 && data) end(null, data); else end(x.status || 'error', data);
    };
    x.onerror = x.ontimeout = function () { end('red'); };
    x.send(JSON.stringify(body));
  };

  // Las horas llegan con el reloj del negocio. Se leen todas como UTC para que la zona del
  // celular o del televisor no las mueva.
  T.time = function (s) { return s ? Date.parse(s + 'Z') : null; };
  T.hour = function (ms) {
    var d = new Date(ms), h = d.getUTCHours(), m = d.getUTCMinutes();
    return (h % 12 || 12) + ':' + (m < 10 ? '0' : '') + m;
  };
  T.hourFull = function (ms) { return T.hour(ms) + (new Date(ms).getUTCHours() < 12 ? ' a. m.' : ' p. m.'); };

  // Reloj del negocio, aunque el del equipo esté mal puesto
  var base = null, at = 0;
  T.setNow = function (s) { base = T.time(s); at = Date.now(); };
  T.now = function () { return base === null ? null : base + (Date.now() - at); };

  T.el = function (tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined && text !== null) e.textContent = text;
    return e;
  };

  // La placa se dibuja: la letra siempre cabe, tenga el equipo la fuente que tenga
  T.plate = function (o) {
    var NS = 'http://www.w3.org/2000/svg', text = o.plate || 'N.º ' + o.number;
    var svg = document.createElementNS(NS, 'svg'), r = document.createElementNS(NS, 'rect'), t = document.createElementNS(NS, 'text');
    svg.setAttribute('viewBox', '0 0 270 100');
    svg.setAttribute('class', 'plate');
    svg.setAttribute('role', 'img');
    svg.setAttribute('aria-label', o.plate ? 'Placa ' + o.plate : 'Trabajo número ' + o.number);
    r.setAttribute('x', 2); r.setAttribute('y', 2); r.setAttribute('width', 266); r.setAttribute('height', 96);
    r.setAttribute('rx', 10); r.setAttribute('fill', '#F8D21C'); r.setAttribute('stroke', '#14161A'); r.setAttribute('stroke-width', 3);
    t.setAttribute('x', 135); t.setAttribute('y', 77); t.setAttribute('text-anchor', 'middle');
    t.setAttribute('font-size', 76); t.setAttribute('font-weight', 700); t.setAttribute('fill', '#14161A');
    t.setAttribute('font-family', '"Roboto Condensed", "Arial Narrow", Inter, Roboto, Arial, sans-serif');
    t.setAttribute('textLength', Math.min(224, 37 * text.length)); t.setAttribute('lengthAdjust', 'spacingAndGlyphs');
    t.textContent = text;
    svg.appendChild(r); svg.appendChild(t);
    return svg;
  };

  // El navegador solo deja sonar después de un toque
  var ctx = null;
  T.soundOn = function () { return !!ctx && ctx.state === 'running'; };
  T.enableSound = function (then) {
    var C = window.AudioContext || window.webkitAudioContext;
    if (!C) return then(false);
    try {
      ctx = ctx || new C();
      var p = ctx.resume ? ctx.resume() : null;
      if (p && p.then) p.then(function () { then(T.soundOn()); }, function () { then(false); });
      else then(true);
    } catch (e) { then(false); }
  };
  T.chime = function () {
    if (!ctx) return;
    var notes = [659, 880, 1175];
    for (var i = 0; i < notes.length; i++) {
      var o = ctx.createOscillator(), g = ctx.createGain(), s = ctx.currentTime + i * 0.22;
      o.frequency.value = notes[i];
      g.gain.setValueAtTime(0.0001, s);
      g.gain.exponentialRampToValueAtTime(0.5, s + 0.03);
      g.gain.exponentialRampToValueAtTime(0.0001, s + 0.7);
      o.connect(g); g.connect(ctx.destination);
      o.start(s); o.stop(s + 0.75);
    }
  };

  // Que la pantalla no se apague mientras se mira
  T.stayAwake = function () {
    if (!navigator.wakeLock || document.visibilityState !== 'visible') return;
    navigator.wakeLock.request('screen').then(null, function () {});
  };

  window.Turnos = T;
})();
