'use strict';
'require view';
'require rpc';
'require poll';
'require ui';
'require dom';

// reject: los errores de ubus (p. ej. permiso denegado) llegan como excepción, no como un número
const llamar = (method, params) => rpc.declare({ object: 'flujos', method, params: params ?? [], reject: true });
const rResumen = llamar('resumen'), rApps = llamar('apps'), rClientes = llamar('clientes'),
	rCliente = llamar('cliente', ['id']), rActivos = llamar('activos'), rLinea = llamar('linea'),
	rSinClas = llamar('sinclasificar'), rEventos = llamar('eventos'), rReiniciar = llamar('reiniciar'),
	rHistorial = llamar('historial'), rAvisos = llamar('avisos'), rAjustes = llamar('ajustes'),
	rAlias = llamar('alias', ['id', 'nombre']), rVigilar = llamar('vigilar', ['id', 'si']),
	rGuardarAvisos = llamar('guardar_avisos', ['avisos']), rProbarAviso = llamar('probar_aviso'),
	rReglaGuardar = llamar('regla_guardar', ['regla']), rReglaBorrar = llamar('regla_borrar', ['id']),
	rAsignar = llamar('asignar', ['valor', 'app', 'cat']), rDesasignar = llamar('desasignar', ['app', 'valor']),
	rBorrarAvisos = llamar('borrar_avisos');
const DIAS = [_('Dom'), _('Lun'), _('Mar'), _('Mié'), _('Jue'), _('Vie'), _('Sáb')];
const TIPOS_AVISO = { nuevo_equipo: _('Equipo nuevo'), dns_externo: _('DNS propio'), vigilados: _('Vigilado'), consumo: _('Consumo'), app_nueva: _('App nueva') };

const COLORES = {
	'Video': '#e5484d', 'Música': '#1db954', 'Mensajería': '#25a8e0', 'Videollamadas': '#3e63dd',
	'Redes sociales': '#d6409f', 'Juegos': '#8e4ec6', 'Búsqueda': '#4285f4', 'Correo': '#0091ff',
	'Nube': '#00a2c7', 'Desarrollo': '#6e56cf', 'Productividad': '#f76b15', 'IA': '#d97757',
	'Actualizaciones': '#ffb224', 'Sistema': '#8b8d98', 'Seguridad': '#30a46c', 'Compras': '#f5d90a',
	'Finanzas': '#46a758', 'Domótica': '#12a594', 'Publicidad': '#ce2c31', 'CDN': '#6f6e77',
	'Información': '#978365', 'Descargas': '#ff8b3e', 'Administración': '#5b5bd6', 'Local': '#3a9fbf',
	'Sitios web': '#7c8a9e', 'Otros': '#a0a0a8'
};
const color = (cat) => COLORES[cat] ?? '#a0a0a8';
// Nombres que vienen del servicio (aplicaciones, categorías, errores): se traducen al mostrarlos
// con el mismo catálogo; si no hay traducción se ven tal cual. Internamente siguen en español.
const T = (x) => (typeof x == 'string' && x !== '') ? _(x) : x;

const CSS = `
.zf-kpis{display:grid;grid-template-columns:repeat(auto-fit,minmax(150px,1fr));gap:.75rem;margin:0 0 1rem}
.zf-kpi{padding:.75rem 1rem;border-radius:10px;background:var(--background-color-low,rgba(127,127,127,.08));border:1px solid var(--border-color-medium,rgba(127,127,127,.25))}
.zf-kpi b{display:block;font-size:1.45rem;line-height:1.2;color:var(--primary-color-high,inherit)}
.zf-kpi span{font-size:.8rem;opacity:.75}
.zf-chip{display:inline-flex;align-items:center;gap:.4em;white-space:nowrap}
.zf-dot{width:.7em;height:.7em;border-radius:50%;flex:none}
.zf-bar{height:6px;border-radius:3px;background:var(--border-color-medium,rgba(127,127,127,.25));overflow:hidden;min-width:60px}
.zf-bar i{display:block;height:100%;border-radius:3px}
.zf-sub{font-size:.8rem;opacity:.7}
.zf-row{cursor:pointer}
.zf-row:hover{background:var(--background-color-low,rgba(127,127,127,.08))}
.zf-det td{background:var(--background-color-low,rgba(127,127,127,.06));padding:.5rem 1rem 1rem}
.zf-mini{width:100%;border-collapse:collapse;font-size:.88rem}
.zf-mini td,.zf-mini th{padding:.25rem .5rem;text-align:left;border-bottom:1px solid var(--border-color-medium,rgba(127,127,127,.2))}
.zf-tools{display:flex;gap:.5rem;align-items:center;flex-wrap:wrap;margin:.5rem 0 1rem}
.zf-tools input{max-width:260px}
.zf-graf{width:100%;height:150px;display:block}
.zf-ley{display:flex;flex-wrap:wrap;gap:.35rem 1rem;font-size:.82rem;margin-top:.4rem}
.zf-tag{font-size:.75rem;padding:.05rem .45rem;border-radius:99px;border:1px solid currentColor;opacity:.8}
.zf-nota{font-size:.82rem;opacity:.75;margin:.25rem 0 1rem}
.zf-tabla{overflow-x:auto;-webkit-overflow-scrolling:touch}
a.zf-ord{color:inherit;text-decoration:none;white-space:nowrap;cursor:pointer}
a.zf-ord:hover{text-decoration:underline}
a.zf-ord-on{color:var(--primary-color-high,#3e63dd)}
.zf-flecha{font-size:.8em}
.zf-ley{margin-bottom:1.25rem}
@media (max-width:700px){
#view .zf-ocultar{display:none!important}
.zf-kpi b{font-size:1.15rem}
.zf-kpis{grid-template-columns:repeat(2,1fr)}
.zf-tabla .td,.zf-tabla .th{padding-left:.35rem;padding-right:.35rem}
.zf-det .td{padding:.4rem}
.zf-mini{font-size:.78rem}
.zf-mini td,.zf-mini th{padding:.2rem .3rem}
.zf-bar{min-width:40px}
}
.zf-tabla td:nth-child(2){white-space:nowrap}
.zf-spark{width:64px;height:16px;vertical-align:middle;margin-left:.35em}
.zf-badge{display:inline-block;font-size:.72rem;padding:0 .4rem;border-radius:99px;margin:.15rem .25rem 0 0;color:#fff;white-space:nowrap}
.zf-acc{display:flex;gap:.4rem;flex-wrap:wrap;margin:.25rem 0 .75rem}
.zf-sec{margin:0 0 1.75rem}
.zf-form{display:flex;flex-wrap:wrap;gap:.5rem .75rem;align-items:flex-end;margin:.5rem 0}
.zf-form label{display:flex;flex-direction:column;font-size:.8rem;gap:.2rem}
.zf-form input[type=text],.zf-form input[type=url],.zf-form select{min-width:180px}
.zf-form input[type=time]{min-width:7em}
.zf-dias{display:flex;gap:.3rem;flex-wrap:wrap}
.zf-dias label{flex-direction:row;align-items:center;gap:.2rem;font-size:.85rem}
.zf-chk{display:flex;flex-direction:row!important;align-items:center;gap:.35rem;font-size:.9rem!important}
.zf-dbar{display:flex;align-items:flex-end;gap:6px;height:140px;margin:.5rem 0 .25rem}
.zf-dbar>div{flex:1;display:flex;flex-direction:column-reverse;min-width:0;max-width:90px;cursor:pointer}
.zf-dbar>div i{display:block;width:100%}
.zf-dlab{display:flex;gap:6px;font-size:.75rem;opacity:.75}
.zf-dlab span{flex:1;text-align:center;min-width:0;max-width:90px;overflow:hidden}
.zf-mas{min-width:1.9em;padding:0 .4em!important;margin-right:.45em;line-height:1.5;font-weight:bold}
.zf-mas-hueco{display:inline-block;width:1.9em;margin-right:.45em}
.zf-hijo td{background:var(--background-color-low,rgba(127,127,127,.06));padding-top:.2rem!important;padding-bottom:.2rem!important}
`;

function bytes(n) { return '%1024.1mB'.format(n || 0); }
function vel(n) { return '%1000.1mbit/s'.format((n || 0) * 8); }
function spark(h, col) {
	if (!h || h.length < 2) return '';
	const max = Math.max(1, ...h), W = 64, H = 16, d = W / (h.length - 1);
	const pts = h.map((v, i) => (i * d).toFixed(1) + ',' + (H - 1 - v * (H - 2) / max).toFixed(1)).join(' ');
	const x = E('span');
	x.innerHTML = `<svg class="zf-spark" viewBox="0 0 ${W} ${H}"><polyline fill="none" stroke="${col ?? 'currentColor'}" stroke-width="1.5" points="${pts}"/></svg>`;
	return x.firstChild;
}
function badge(txt, col, title) { return E('span', { class: 'zf-badge', style: 'background:' + col, title: title ?? '' }, txt); }
// dominio base para sugerir al asignar (www.algo.com → algo.com; www.algo.co.uk → algo.co.uk)
function base(d) {
	const p = d.split('.');
	if (p.length <= 2) return d;
	const sld = ['com', 'net', 'org', 'gob', 'gov', 'edu', 'co', 'ac'];
	return (sld.includes(p[p.length - 2]) && p[p.length - 1].length == 2) ? p.slice(-3).join('.') : p.slice(-2).join('.');
}
function hace(t) {
	const s = Math.max(0, Math.floor(Date.now() / 1000) - t);
	if (s < 60) return _('ahora');
	if (s < 3600) return _('hace %d min').format(Math.floor(s / 60));
	if (s < 86400) return _('hace %d h').format(Math.floor(s / 3600));
	return _('hace %d d').format(Math.floor(s / 86400));
}
function fecha(t) { return new Date(t * 1000).toLocaleString(); }
function chip(app, cat) {
	return E('span', { class: 'zf-chip', title: T(cat) }, [E('span', { class: 'zf-dot', style: 'background:' + color(cat) }), T(app)]);
}
function barra(v, max, cat) {
	const p = max > 0 ? Math.max(1, Math.round(v * 100 / max)) : 0;
	return E('div', { class: 'zf-bar' }, E('i', { style: `width:${p}%;background:${color(cat)}` }));
}
// Columnas de una tabla ordenable:
//   { t: título, k: clave de orden, txt: true si es texto, o: true si se oculta en el móvil, v: fila => valor }
//   { t: título, partes: [{ t, k, v }, …] }  → varias claves en una misma cabecera (bajada / subida)
const comparar = (x, y) => (typeof x == 'string' || typeof y == 'string')
	? String(x ?? '').localeCompare(String(y ?? ''), undefined, { numeric: true, sensitivity: 'base' })
	: (x ?? 0) - (y ?? 0);
function td(c, ocultar) { return E('td', { class: 'td' + (ocultar ? ' zf-ocultar' : '') }, c); }

function grafica(lista, clave, nombres) {
	// barras apiladas de las 24 h; clave = 'apps' | 'cli'
	const tot = {};
	lista.forEach(b => Object.entries(b[clave] ?? {}).forEach(([k, v]) => tot[k] = (tot[k] ?? 0) + v));
	const top = Object.keys(tot).sort((a, b) => tot[b] - tot[a]).slice(0, 7);
	const max = Math.max(1, ...lista.map(b => Object.values(b[clave] ?? {}).reduce((a, c) => a + c, 0)));
	const n = Math.max(lista.length, 1), W = 600, H = 140, w = W / Math.max(n, 48);
	const paleta = ['#3e9bff', '#e5484d', '#1db954', '#8e4ec6', '#ffb224', '#12a594', '#d6409f', '#a0a0a8'];
	const col = (k) => clave == 'apps' ? color(nombres[k]) : paleta[top.indexOf(k)] ?? paleta[7];
	let rects = '';
	lista.forEach((b, i) => {
		let y = H;
		const x = (W - n * w) + i * w;
		const vals = b[clave] ?? {};
		let resto = Object.entries(vals).filter(([k]) => !top.includes(k)).reduce((a, [, v]) => a + v, 0);
		[...top, '__resto'].forEach(k => {
			const v = k == '__resto' ? resto : (vals[k] ?? 0);
			if (!v) return;
			const h = v * H / max;
			y -= h;
			const c = k == '__resto' ? '#a0a0a888' : col(k);
			rects += `<rect x="${x.toFixed(1)}" y="${y.toFixed(1)}" width="${Math.max(w - .6, .6).toFixed(1)}" height="${h.toFixed(1)}" fill="${c}"><title>${new Date(b.t * 1000).toLocaleTimeString()} · ${k == '__resto' ? _('Otros') : (clave == 'apps' ? T(k) : (nombres[k] ?? k))}: ${bytes(v)}</title></rect>`;
		});
	});
	const svg = E('div');
	svg.innerHTML = `<svg class="zf-graf" viewBox="0 0 ${W} ${H}" preserveAspectRatio="none">${rects}</svg>`;
	return E('div', {}, [svg.firstChild,
		E('div', { class: 'zf-ley' }, top.map(k => E('span', { class: 'zf-chip' }, [E('span', { class: 'zf-dot', style: 'background:' + col(k) }), (clave == 'cli' ? (nombres[k] ?? k) : T(k)) + ' · ' + bytes(tot[k])])))]);
}

return view.extend({
	tab: 'apps',
	abiertos: {},
	filtro: '',
	orden: (() => { try { return JSON.parse(localStorage.getItem('flujos-orden')) ?? {}; } catch (e) { return {}; } })(),

	// orden actual de una tabla: { k, asc }
	ordenDe(id, def) { return this.orden[id] ?? def; },

	ordenar(id, lista, cols, def) {
		const o = this.ordenDe(id, def);
		const col = cols.flatMap(c => c.partes ?? [c]).find(c => c.k == o.k);
		if (!col?.v) return lista;
		return lista.slice().sort((a, b) => comparar(col.v(a), col.v(b)) * (o.asc ? 1 : -1) || comparar(cols[0].v?.(a), cols[0].v?.(b)));
	},

	cambiarOrden(id, k, txt, def) {
		const o = this.ordenDe(id, def);
		// misma columna: invertir; otra: texto A→Z, números de mayor a menor
		this.orden[id] = (o.k == k) ? { k, asc: !o.asc } : { k, asc: !!txt };
		try { localStorage.setItem('flujos-orden', JSON.stringify(this.orden)); } catch (e) {}
		this.pintar(this.ultimo);
	},

	enlaceOrden(id, c, def) {
		const o = this.ordenDe(id, def);
		const activo = o.k == c.k;
		return E('a', { href: '#', class: 'zf-ord' + (activo ? ' zf-ord-on' : ''), title: _('Ordenar por %s').format(c.t),
			click: ev => { ev.preventDefault(); ev.stopPropagation(); this.cambiarOrden(id, c.k, c.txt, def); } },
			[c.t, E('span', { class: 'zf-flecha' }, activo ? (o.asc ? ' ▲' : ' ▼') : '')]);
	},

	cabecera(id, cols, def, mini) {
		return E('tr', { class: mini ? '' : 'tr table-titles' }, cols.map(c => E('th', { class: (mini ? '' : 'th') + (c.o ? ' zf-ocultar' : '') },
			c.partes ? c.partes.flatMap((p, i) => i ? [' / ', this.enlaceOrden(id, p, def)] : [this.enlaceOrden(id, p, def)])
				: (c.k ? this.enlaceOrden(id, c, def) : c.t))));
	},

	tabla(id, cols, def, filas, vacia) {
		return E('div', { class: 'zf-tabla' }, E('table', { class: 'table' }, [
			this.cabecera(id, cols, def),
			...(filas.length ? filas : [E('tr', { class: 'tr placeholder' }, E('td', { class: 'td', colspan: cols.length }, E('em', {}, vacia ?? _('Sin datos todavía'))))])
		]));
	},

	load() { return rResumen().then(r => [r], e => [null, e]); },

	avisoMemoria(r) {
		const m = r.memoria;
		if (!m || m.nivel == 'normal') return '';
		const critico = m.nivel == 'critico';
		return E('div', { class: 'alert-message ' + (critico ? 'error' : 'warning') }, [
			E('strong', {}, critico ? _('Modo ahorro de memoria: capturas en pausa') : _('Memoria baja: el servicio se ha recortado')),
			E('p', {}, critico
				? _('La RAM libre del router (%.1f %%) bajó del mínimo configurado (%d %%). Se pausó la captura de nombres y se vaciaron las tablas; la cuenta de tráfico por cliente sigue funcionando. Se reanuda sola al recuperarse.').format(m.libre_pct, m.minima_pct)
				: _('RAM libre del router: %.1f %% (mínimo %d %%). Se redujeron las tablas de nombres y se pausó el DNS inverso; todo lo demás sigue igual.').format(m.libre_pct, m.minima_pct))
		]);
	},

	kpis(r) {
		const dur = r.ahora - r.inicio;
		const m = r.memoria ?? {};
		return E('div', { class: 'zf-kpis' }, [
			E('div', { class: 'zf-kpi', title: _('Velocidad total de la red en los últimos %d s').format(r.intervalo) }, [
				E('b', {}, ['↓ ' + vel(r.vel?.b), spark(r.vel?.h, 'var(--primary-color-high,#3e63dd)')]),
				E('span', {}, _('ahora · ↑ %s').format(vel(r.vel?.s)))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, r.clientes), E('span', {}, _('clientes vistos'))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, r.apps), E('span', {}, _('aplicaciones'))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, r.activos), E('span', {}, _('conexiones activas'))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, bytes(r.baj)), E('span', {}, _('descargado'))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, bytes(r.sub)), E('span', {}, _('subido'))]),
			E('div', { class: 'zf-kpi', title: _('Mínimo libre garantizado: %d %% · tope del servicio: %d MB').format(m.minima_pct ?? 20, m.max_propio_mb ?? 64) }, [
				E('b', { style: m.nivel == 'critico' ? 'color:var(--error-color-high,#e5484d)' : m.nivel == 'alerta' ? 'color:var(--warn-color-high,#f76b15)' : '' },
					m.libre_pct != null ? '%.0f %%'.format(m.libre_pct) : '—'),
				E('span', {}, _('RAM libre del router · servicio %s').format(bytes((m.propio_kb ?? 0) * 1024)))]),
			E('div', { class: 'zf-kpi' }, [E('b', {}, dur > 86400 ? '%dd %dh'.format(dur / 86400, (dur % 86400) / 3600) : '%dh %dm'.format(dur / 3600, (dur % 3600) / 60)),
				E('span', {}, r.guardar_flash ? _('midiendo (copia diaria en flash)') : _('midiendo (solo en RAM)'))])
		]);
	},

	pestañas() {
		const nav = this.ultimo?.resumen?.avisos_24h;
		const t = [['apps', _('Aplicaciones')], ['clientes', _('Clientes')], ['vivo', _('En vivo')], ['historial', _('Historial')],
			['eventos', _('Actividad')], ['avisos', nav ? _('Avisos (%d)').format(nav) : _('Avisos')], ['sin', _('Sin clasificar')], ['control', _('Control')]];
		return E('ul', { class: 'cbi-tabmenu' }, t.map(([id, nom]) => E('li', { class: 'cbi-tab' + (this.tab == id ? '' : '-disabled') },
			E('a', { href: '#', click: ev => { ev.preventDefault(); this.tab = id; this.abiertos = {}; this.refrescar(true); } }, nom))));
	},

	herramientas() {
		return E('div', { class: 'zf-tools' }, [
			E('input', { type: 'search', class: 'cbi-input-text', placeholder: _('Filtrar…'), value: this.filtro,
				input: ev => { this.filtro = ev.target.value.toLowerCase(); this.pintar(this.ultimo); } }),
			E('span', { style: 'flex:1' }),
			E('button', { class: 'btn cbi-button cbi-button-negative', click: ui.createHandlerFn(this, () => {
				if (!confirm(_('¿Borrar todas las estadísticas acumuladas?'))) return;
				return rReiniciar().then(() => this.refrescar());
			}) }, _('Reiniciar estadísticas'))
		]);
	},

	coincide(...t) { return !this.filtro || t.some(x => String(x ?? '').toLowerCase().includes(this.filtro)); },

	vApps(d) {
		const cols = [
			{ t: _('Aplicación'), k: 'app', txt: true, v: a => T(a.app) },
			{ t: _('Total'), k: 'total', v: a => a.sub + a.baj },
			{ t: _('Bajada / subida'), o: true, partes: [{ t: _('Bajada'), k: 'baj', v: a => a.baj }, { t: _('Subida'), k: 'sub', v: a => a.sub }] },
			{ t: _('Quién'), k: 'quien', v: a => a.clientes.length },
			{ t: _('Conexiones'), k: 'con', o: true, v: a => a.con },
			{ t: _('Última vez'), k: 'ultimo', o: true, v: a => a.ultimo }
		];
		const def = { k: 'total', asc: false };
		const colsDet = [
			{ t: _('Cliente'), k: 'nombre', txt: true, v: c => c.nombre },
			{ t: _('Tráfico'), partes: [{ t: '↓', k: 'baj', v: c => c.baj }, { t: '↑', k: 'sub', v: c => c.sub }] },
			{ t: _('Primera vez'), k: 'primero', o: true, v: c => c.primero },
			{ t: _('Última vez'), k: 'ultimo', v: c => c.ultimo }
		];
		const defDet = { k: 'baj', asc: false };
		const l = this.ordenar('apps', d.apps.lista.filter(a => this.coincide(a.app, a.cat, T(a.app), T(a.cat), ...a.clientes.map(c => c.nombre))), cols, def);
		const max = Math.max(1, ...l.map(a => a.sub + a.baj));
		const cats = {};
		d.apps.lista.forEach(a => cats[a.app] = a.cat);
		const filas = [];
		l.forEach(a => {
			const abierto = this.abiertos[a.app];
			filas.push(E('tr', { class: 'tr zf-row', click: () => { this.abiertos[a.app] = !abierto; this.pintar(this.ultimo); } }, [
				td([chip(a.app, a.cat), ' ', E('span', { class: 'zf-tag zf-ocultar', style: 'color:' + color(a.cat) }, T(a.cat))]),
				td(E('div', {}, [bytes(a.sub + a.baj), barra(a.sub + a.baj, max, a.cat)])),
				td(E('span', { class: 'zf-sub' }, '↓ %s · ↑ %s'.format(bytes(a.baj), bytes(a.sub))), true),
				td(a.clientes.length == 1 ? a.clientes[0].nombre : _('%d clientes').format(a.clientes.length)),
				td(a.con, true),
				td(hace(a.ultimo), true)
			]));
			if (abierto) filas.push(E('tr', { class: 'tr zf-det' }, E('td', { class: 'td', colspan: cols.length },
				E('table', { class: 'zf-mini' }, [
					this.cabecera('apps-det', colsDet, defDet, true),
					...this.ordenar('apps-det', a.clientes, colsDet, defDet).map(c => E('tr', {}, [E('td', {}, c.nombre), E('td', {}, '↓ %s · ↑ %s'.format(bytes(c.baj), bytes(c.sub))), E('td', { class: 'zf-ocultar' }, fecha(c.primero)), E('td', {}, hace(c.ultimo))]))
				]))));
		});
		return E('div', {}, [
			E('h3', {}, _('Últimas 24 horas')),
			grafica(d.linea?.lista ?? [], 'apps', cats),
			E('h3', {}, _('Aplicaciones')),
			E('p', { class: 'zf-nota' }, _('Pulsa una aplicación para ver qué clientes la usan o la han usado.')),
			this.tabla('apps', cols, def, filas)
		]);
	},

	vClientes(d) {
		const cols = [
			{ t: _('Cliente'), k: 'nombre', txt: true, v: c => c.nombre },
			{ t: _('Ahora'), k: 'vel', v: c => c.vs + c.vb },
			{ t: _('Total'), k: 'total', v: c => c.sub + c.baj },
			{ t: _('Bajada / subida'), o: true, partes: [{ t: _('Bajada'), k: 'baj', v: c => c.baj }, { t: _('Subida'), k: 'sub', v: c => c.sub }] },
			{ t: _('Aplicaciones principales'), k: 'napps', o: true, v: c => c.apps.length },
			{ t: _('Última actividad'), k: 'ultimo', v: c => c.ultimo }
		];
		const def = { k: 'total', asc: false };
		const colsDet = [
			{ t: _('Aplicación'), k: 'app', txt: true, v: a => T(a.app) },
			{ t: _('Tráfico'), partes: [{ t: '↓', k: 'baj', v: a => a.baj }, { t: '↑', k: 'sub', v: a => a.sub }] },
			{ t: _('Sitios'), o: true },
			{ t: _('Desde'), k: 'primero', o: true, v: a => a.primero },
			{ t: _('Última vez'), k: 'ultimo', v: a => a.ultimo }
		];
		const defDet = { k: 'baj', asc: false };
		const l = this.ordenar('clientes', d.clientes.lista.filter(c => this.coincide(c.nombre, c.nombre_red, c.ip, c.mac, c.fab, ...c.apps.map(a => a.app), ...c.apps.map(a => T(a.app)))), cols, def);
		const max = Math.max(1, ...l.map(c => c.sub + c.baj));
		const nombres = {};
		d.clientes.lista.forEach(c => nombres[c.id] = c.nombre);
		const filas = [];
		l.forEach(c => {
			const abierto = this.abiertos[c.id];
			const top = c.apps.slice(0, 4);
			filas.push(E('tr', { class: 'tr zf-row', click: () => {
				this.abiertos[c.id] = !abierto;
				if (!abierto) rCliente(c.id).then(x => { this.detalle = x; this.pintar(this.ultimo); });
				this.pintar(this.ultimo);
			} }, [
				td(E('div', {}, [E('strong', {}, c.nombre),
					c.alias && c.nombre_red ? E('span', { class: 'zf-sub' }, ' (' + c.nombre_red + ')') : '',
					E('div', { class: 'zf-sub' }, [c.ip, c.mac ? ' · ' + c.mac : '', c.fab ? ' · ' + c.fab : '']),
					E('div', {}, [
						c.dnsext ? badge(_('DNS propio'), '#f76b15', _('%s → %s (%s)').format(T(c.dnsext.tipo), c.dnsext.dest, hace(c.dnsext.t))) : '',
						c.vigilado ? badge(_('vigilado'), '#8e4ec6', c.vigsal ? _('Última salida a internet: %s (%s)').format(c.vigsal.dest, hace(c.vigsal.t)) : _('Sin salidas a internet registradas')) : '',
						c.reglas ? badge(_('%d bloqueo(s)').format(c.reglas), '#e5484d') : ''])])),
				td(c.vs + c.vb > 0 ? E('span', { style: 'white-space:nowrap' }, [vel(c.vb + c.vs), spark(c.hv)]) : E('span', { class: 'zf-sub' }, '—')),
				td(E('div', {}, [bytes(c.sub + c.baj), barra(c.sub + c.baj, max, 'Local')])),
				td(E('span', { class: 'zf-sub' }, '↓ %s · ↑ %s'.format(bytes(c.baj), bytes(c.sub))), true),
				td(E('div', { style: 'display:flex;flex-wrap:wrap;gap:.2rem .8rem' }, top.map(a => chip(a.app, a.cat))), true),
				td(hace(c.ultimo))
			]));
			if (abierto) {
				const x = this.detalle?.id == c.id ? this.detalle : null;
				filas.push(E('tr', { class: 'tr zf-det' }, E('td', { class: 'td', colspan: cols.length }, x ? [
					this.accionesCliente(c),
					grafica((x.linea ?? []).map(b => ({ t: b.t, cli: { [c.id]: b.b } })), 'cli', nombres),
					E('table', { class: 'zf-mini' }, [
						this.cabecera('clientes-det', colsDet, defDet, true),
						...this.ordenar('clientes-det', x.apps, colsDet, defDet).map(a => E('tr', {}, [
							E('td', {}, chip(a.app, a.cat)),
							E('td', {}, '↓ %s · ↑ %s'.format(bytes(a.baj), bytes(a.sub))),
							E('td', { class: 'zf-ocultar zf-sub' }, a.doms.slice(0, 4).map(o => o.d).join(', ')),
							E('td', { class: 'zf-ocultar' }, fecha(a.primero)),
							E('td', {}, hace(a.ultimo))
						]))
					])
				] : E('em', {}, _('Cargando…')))));
			}
		});
		return E('div', {}, [
			E('h3', {}, _('Últimas 24 horas por cliente')),
			grafica(d.linea?.lista ?? [], 'cli', nombres),
			E('h3', {}, _('Clientes')),
			E('p', { class: 'zf-nota' }, _('Pulsa un cliente para ver todas las aplicaciones que ha usado y los sitios.')),
			this.tabla('clientes', cols, def, filas)
		]);
	},

	vVivo(d) {
		// el servicio agrupa por cliente + aplicación: una fila por grupo; «+» despliega sus conexiones
		const cols = [
			{ t: _('Cliente'), k: 'nombre', txt: true, v: g => g.nombre },
			{ t: _('Aplicación'), k: 'app', txt: true, v: g => T(g.app) },
			{ t: _('Sitio / destino'), k: 'dest', txt: true, o: true, v: g => g.dest },
			{ t: _('Conexiones'), k: 'n', o: true, v: g => g.n },
			{ t: _('Velocidad'), k: 'vel', v: g => g.vel },
			{ t: _('Transferido'), k: 'total', o: true, v: g => g.sub + g.baj },
			{ t: _('Desde'), k: 'desde', o: true, v: g => g.desde }
		];
		const def = { k: 'vel', asc: false };
		const destino = f => E('span', { class: 'zf-sub' }, [(f.entrante ? '⇠ ' : '') + (f.dom ?? f.remoto), ' ', E('span', { style: 'opacity:.6' }, f.proto + '/' + f.puerto),
			f.fuente == 'memoria' ? E('span', { class: 'zf-tag', style: 'margin-left:.4em', title: _('Nombre recordado de una conexión anterior a esta IP') }, _('recordado'))
			: f.fuente == 'ptr' ? E('span', { class: 'zf-tag', style: 'margin-left:.4em', title: _('Nombre obtenido por DNS inverso de la IP') }, 'PTR') : '']);
		const grupos = d.activos.lista.filter(g => this.coincide(g.nombre, g.app, T(g.app), g.dest, ...g.hijos.map(f => f.dom ?? f.remoto)));
		const l = this.ordenar('vivo', grupos, cols, def);
		const filas = [];
		l.forEach(g => {
			const clave = 'vivo|' + g.id + '|' + g.app;
			const abierto = !!this.abiertos[clave];
			const varios = g.n > 1;
			const alternar = () => { this.abiertos[clave] = !abierto; this.pintar(this.ultimo); };
			filas.push(E('tr', { class: 'tr' + (varios ? ' zf-row' : ''), click: varios ? alternar : null }, [
				td(E('span', { style: 'white-space:nowrap' }, [
					varios ? E('button', { class: 'btn cbi-button zf-mas', title: abierto ? _('Ocultar las conexiones') : _('Ver las %d conexiones').format(g.n),
						click: ev => { ev.stopPropagation(); alternar(); } }, abierto ? '−' : '+') : E('span', { class: 'zf-mas-hueco' }),
					g.nombre])),
				td([chip(g.app, g.cat), varios ? E('span', { class: 'zf-tag', style: 'margin-left:.4em', title: _('%d conexiones agrupadas').format(g.n) }, '×' + g.n) : '']),
				td(varios ? E('span', { class: 'zf-sub' }, g.ndest > 1 ? _('%s y %d destinos más').format(g.dest, g.ndest - 1) : [g.hijos[0].entrante ? '⇠ ' : '', g.dest, ' ', E('span', { style: 'opacity:.6' }, g.hijos[0].proto + '/' + g.hijos[0].puerto)])
					: destino(g.hijos[0]), true),
				td(g.n, true),
				td(g.vel > 0 ? vel(g.vel) : '—'),
				td(bytes(g.sub + g.baj), true),
				td(hace(g.desde), true)
			]));
			if (varios && abierto) {
				g.hijos.forEach(f => filas.push(E('tr', { class: 'tr zf-hijo' }, [
					td(''), td(''), td(destino(f), true), td('', true),
					td(f.vel > 0 ? vel(f.vel) : '—'), td(bytes(f.sub + f.baj), true), td(hace(f.desde), true)])));
				if (g.n > g.hijos.length)
					filas.push(E('tr', { class: 'tr zf-hijo' }, E('td', { class: 'td', colspan: cols.length },
						E('em', { class: 'zf-sub' }, _('… y %d conexiones más (se muestran las %d más activas)').format(g.n - g.hijos.length, g.hijos.length)))));
			}
		});
		return E('div', {}, [
			E('p', { class: 'zf-nota' }, _('%d conexiones abiertas ahora mismo, agrupadas por cliente y aplicación (%d grupos). Pulsa + para ver las conexiones de un grupo. Se actualiza cada %d s.').format(d.activos.total, d.activos.grupos, d.resumen.intervalo)),
			this.tabla('vivo', cols, def, filas)
		]);
	},

	vEventos(d) {
		const cols = [
			{ t: _('Cuándo'), k: 't', v: e => e.t },
			{ t: _('Cliente'), k: 'nombre', txt: true, v: e => e.nombre },
			{ t: _('Aplicación'), k: 'app', txt: true, v: e => T(e.app) },
			{ t: _('Sitio'), k: 'dom', txt: true, o: true, v: e => e.dom ?? '' }
		];
		const def = { k: 't', asc: false };
		const l = this.ordenar('eventos', d.eventos.lista.filter(e => this.coincide(e.nombre, e.app, T(e.app), e.dom)), cols, def);
		return E('div', {}, [
			E('p', { class: 'zf-nota' }, _('La primera vez que cada cliente usó cada aplicación desde que empezó la medición.')),
			this.tabla('eventos', cols, def,
				l.map(e => E('tr', { class: 'tr' }, [td(E('span', { title: fecha(e.t) }, hace(e.t))), td(e.nombre), td(chip(e.app, e.cat)), td(E('span', { class: 'zf-sub' }, e.dom ?? ''), true)])))
		]);
	},

	vSin(d) {
		const cols = [
			{ t: _('Dominio o IP'), k: 'nombre', txt: true, v: s => s.nombre },
			{ t: _('Tráfico'), k: 'bytes', v: s => s.bytes },
			{ t: _('Puerto'), k: 'puerto', txt: true, o: true, v: s => s.puerto },
			{ t: _('Clientes'), k: 'ncli', v: s => s.clientes.length },
			{ t: _('Última vez'), k: 'ultimo', v: s => s.ultimo }
		];
		const def = { k: 'bytes', asc: false };
		const l = this.ordenar('sin', d.sin.lista.filter(s => this.coincide(s.nombre, s.ptr, ...s.clientes)), cols, def);
		return E('div', {}, [
			E('p', { class: 'zf-nota' }, _('La clasificación es automática: por el nombre de la conexión (DNS, SNI, QUIC), por el DNS inverso, y por la red del proveedor (Google, Meta, Amazon, Akamai, Cloudflare…). Los sitios sin firma se agrupan solos por su dominio. Aquí solo queda lo que no se pudo identificar de ninguna forma; «Asignar» es opcional, por si quieres corregir algo a mano.')),
			this.tabla('sin', [...cols, { t: '' }], def,
				l.map(s => E('tr', { class: 'tr' }, [td([E('code', {}, s.nombre), s.ptr ? E('div', { class: 'zf-sub', title: _('DNS inverso (PTR)') }, s.ptr) : '']), td(bytes(s.bytes)), td(s.puerto, true), td(s.clientes.join(', ')), td(hace(s.ultimo)),
					td(E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => this.dialogoAsignar(s)) }, _('Asignar…')))])))
		]);
	},

	accionesCliente(c) {
		return E('div', { class: 'zf-acc' }, [
			E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => {
				const i = E('input', { type: 'text', class: 'cbi-input-text', value: c.alias ?? '', placeholder: c.nombre_red ?? c.ip, maxlength: 40 });
				ui.showModal(_('Nombre para %s').format(c.nombre), [
					E('p', {}, _('Déjalo vacío para volver al nombre de la red (DHCP).')), i,
					E('div', { class: 'right' }, [
						E('button', { class: 'btn', click: ui.hideModal }, _('Cancelar')), ' ',
						E('button', { class: 'btn cbi-button-action', click: ui.createHandlerFn(this, () =>
							rAlias(c.id, i.value.trim()).then(r => { ui.hideModal(); return this.trasGuardar(r); })) }, _('Guardar'))])
				]);
				i.focus();
			}) }, _('Cambiar nombre')),
			E('button', { class: 'btn cbi-button', title: _('Avisa cuando este equipo se conecte a internet o reciba conexiones desde internet (cámaras, NVR, domótica…)'),
				click: ui.createHandlerFn(this, () => rVigilar(c.id, !c.vigilado).then(r => this.trasGuardar(r))) },
				c.vigilado ? _('Dejar de vigilar') : _('Vigilar (no debería salir a internet)')),
			E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => { this.reglaCliente = c.id; this.tab = 'control'; return this.refrescar(true); }) },
				_('Bloquear una aplicación…'))
		]);
	},

	dialogoAsignar(s) {
		return rAjustes().then(aj => {
			const lista = 'zf-apps-asig';
			const valor = E('input', { type: 'text', class: 'cbi-input-text', value: s.tipo == 'ip' ? s.nombre : base(s.nombre) });
			const app = E('input', { type: 'text', class: 'cbi-input-text', list: lista, placeholder: _('p. ej. Netflix o «Trabajo»'), maxlength: 40 });
			const cats = [...new Set(aj.apps.map(a => a.cat))].sort();
			const cat = E('select', { class: 'cbi-input-select' }, [E('option', { value: '' }, _('(la de la aplicación, u «Otros» si es nueva)')), ...cats.map(c => E('option', { value: c }, T(c)))]);
			ui.showModal(_('Asignar %s').format(s.nombre), [
				E('datalist', { id: lista }, aj.apps.map(a => E('option', { value: a.app }))),
				E('div', { class: 'zf-form' }, [
					E('label', {}, [s.tipo == 'ip' ? _('IP') : _('Dominio (incluye sus subdominios)'), valor]),
					E('label', {}, [_('Aplicación (existente o nueva)'), app]),
					E('label', {}, [_('Categoría'), cat])]),
				s.ptr ? E('p', { class: 'zf-nota' }, _('PTR: %s').format(s.ptr)) : '',
				E('div', { class: 'right' }, [
					E('button', { class: 'btn', click: ui.hideModal }, _('Cancelar')), ' ',
					E('button', { class: 'btn cbi-button-action', click: ui.createHandlerFn(this, () => {
						if (!app.value.trim()) { app.focus(); return; }
						return rAsignar(valor.value.trim(), app.value.trim(), cat.value).then(r => {
							if (r.error) { ui.addNotification(null, E('p', {}, T(r.error)), 'warning'); return; }
							ui.hideModal();
							return this.refrescar(true);
						});
					}) }, _('Asignar'))])
			]);
			app.focus();
		});
	},

	vHistorial(d) {
		const dias = d.historial.lista;
		const max = Math.max(1, ...dias.map(x => x.sub + x.baj));
		const top = {}, cats = {};
		dias.forEach(x => x.apps.forEach(a => { top[a.app] = (top[a.app] ?? 0) + a.sub + a.baj; cats[a.app] = a.cat; }));
		const principales = Object.keys(top).sort((a, b) => top[b] - top[a]).slice(0, 6);
		const paleta = ['#3e9bff', '#e5484d', '#1db954', '#8e4ec6', '#ffb224', '#d6409f'];
		const colApp = (p) => paleta[principales.indexOf(p)] ?? '#a0a0a8';
		const nomDia = (k) => { const f = new Date(k + 'T12:00:00'); return DIAS[f.getDay()] + ' ' + f.getDate(); };
		const abrir = (x) => { this.abiertos['dia-' + x.dia] = !this.abiertos['dia-' + x.dia]; this.pintar(this.ultimo); };
		const barras = E('div', { class: 'zf-dbar' }, dias.map(x => {
			const tot = Math.max(1, x.sub + x.baj);
			const resto = tot - x.apps.filter(a => principales.includes(a.app)).reduce((s, a) => s + a.sub + a.baj, 0);
			return E('div', { title: '%s · %s'.format(nomDia(x.dia), bytes(x.sub + x.baj)), style: 'height:' + Math.max(2, tot * 100 / max) + '%', click: () => abrir(x) }, [
				...principales.map(p => { const a = x.apps.find(y => y.app == p); return a ? E('i', { style: `height:${(a.sub + a.baj) * 100 / tot}%;background:${colApp(p)}`, title: T(p) + ': ' + bytes(a.sub + a.baj) }) : ''; }),
				resto > 0 ? E('i', { style: `height:${resto * 100 / tot}%;background:#a0a0a888`, title: _('Otras: %s').format(bytes(resto)) }) : ''
			]);
		}));
		const cols = [
			{ t: _('Día'), k: 'dia', txt: true, v: x => x.dia },
			{ t: _('Total'), k: 'total', v: x => x.sub + x.baj },
			{ t: _('Bajada / subida'), o: true, partes: [{ t: _('Bajada'), k: 'baj', v: x => x.baj }, { t: _('Subida'), k: 'sub', v: x => x.sub }] },
			{ t: _('Aplicaciones principales'), o: true },
			{ t: _('Quién más'), o: true }
		];
		const def = { k: 'dia', asc: false };
		const filas = [];
		this.ordenar('historial', dias, cols, def).forEach(x => {
			filas.push(E('tr', { class: 'tr zf-row', click: () => abrir(x) }, [
				td(E('strong', {}, nomDia(x.dia))), td(bytes(x.sub + x.baj)),
				td(E('span', { class: 'zf-sub' }, '↓ %s · ↑ %s'.format(bytes(x.baj), bytes(x.sub))), true),
				td(E('div', { style: 'display:flex;flex-wrap:wrap;gap:.2rem .8rem' }, x.apps.slice(0, 4).map(a => chip(a.app, a.cat))), true),
				td(E('span', { class: 'zf-sub' }, x.clientes.slice(0, 3).map(c => c.nombre).join(', ')), true)]));
			if (this.abiertos['dia-' + x.dia]) filas.push(E('tr', { class: 'tr zf-det' }, E('td', { class: 'td', colspan: cols.length }, E('div', { style: 'display:flex;gap:2rem;flex-wrap:wrap' }, [
				E('table', { class: 'zf-mini', style: 'flex:1;min-width:260px' }, [E('tr', {}, [E('th', {}, _('Aplicación')), E('th', {}, _('Tráfico'))]),
					...x.apps.map(a => E('tr', {}, [E('td', {}, chip(a.app, a.cat)), E('td', {}, '↓ %s · ↑ %s'.format(bytes(a.baj), bytes(a.sub)))]))]),
				E('table', { class: 'zf-mini', style: 'flex:1;min-width:260px' }, [E('tr', {}, [E('th', {}, _('Cliente')), E('th', {}, _('Tráfico'))]),
					...x.clientes.map(c => E('tr', {}, [E('td', {}, c.nombre), E('td', {}, '↓ %s · ↑ %s'.format(bytes(c.baj), bytes(c.sub)))]))])]))));
		});
		return E('div', {}, [
			E('h3', {}, _('Últimos 8 días')),
			dias.length ? E('div', {}, [barras, E('div', { class: 'zf-dlab' }, dias.map(x => E('span', {}, nomDia(x.dia)))),
				E('div', { class: 'zf-ley' }, principales.map(p => E('span', { class: 'zf-chip' }, [E('span', { class: 'zf-dot', style: 'background:' + colApp(p) }), T(p)])))]) : '',
			E('p', { class: 'zf-nota' }, _('Totales por día, en la RAM del router (se pierden al reiniciar el router). Para guardar meses de historial, usa el archivador del PC. Pulsa un día para ver el detalle.')),
			this.tabla('historial', cols, def, filas)
		]);
	},

	vAvisos(d) {
		const cols = [
			{ t: _('Cuándo'), k: 't', v: a => a.t },
			{ t: _('Tipo'), k: 'tipo', txt: true, v: a => a.tipo },
			{ t: _('Aviso'), k: 'txt', txt: true, v: a => a.txt }
		];
		const def = { k: 't', asc: false };
		const col = { nuevo_equipo: '#3e63dd', dns_externo: '#f76b15', vigilados: '#8e4ec6', consumo: '#e5484d', app_nueva: '#12a594' };
		// los avisos nuevos traen formato + valores: se muestran en el idioma de la página
		const texto = a => a.f ? _(a.f).format(...(a.a ?? []).map(T)) : a.txt;
		const l = this.ordenar('avisos', d.avisos.lista.filter(a => this.coincide(a.txt, texto(a), a.nombre, TIPOS_AVISO[a.tipo])), cols, def);
		return E('div', {}, [
			E('div', { class: 'zf-acc', style: 'align-items:center' }, [
				E('span', { class: 'zf-nota', style: 'margin:0;flex:1' }, _('Todo lo que el router ha detectado. Para recibirlo en el móvil, configura ntfy o Telegram en la pestaña Control. Cada aviso se repite como mucho una vez al día.')),
				d.avisos.lista.length ? E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => {
					if (!confirm(_('¿Borrar la lista de avisos?'))) return;
					return rBorrarAvisos().then(x => this.trasGuardar(x));
				}) }, _('Borrar avisos')) : '']),
			this.tabla('avisos', cols, def, l.map(a => E('tr', { class: 'tr' }, [
				td(E('span', { title: fecha(a.t) }, hace(a.t))), td(badge(TIPOS_AVISO[a.tipo] ?? a.tipo, col[a.tipo] ?? '#888')), td(texto(a))])), _('Sin avisos'))
		]);
	},

	vControl(d) {
		const aj = d.ajustes, clientes = d.clientes.lista.filter(c => c.id != 'router');
		const lista = 'zf-apps-ctl';
		const bloqueables = aj.apps.filter(a => !['Red local', 'Servicios internos', 'Router', 'Router (LuCI)'].includes(a.app));
		// --- reglas ---
		const selCli = E('select', { class: 'cbi-input-select' }, clientes.slice().sort((a, b) => String(a.nombre).localeCompare(String(b.nombre)))
			.map(c => E('option', { value: c.id, selected: c.id == this.reglaCliente ? '' : null }, c.nombre + (c.mac || c.nombre == c.ip ? '' : ' (' + c.ip + ')'))));
		const app = E('input', { type: 'text', class: 'cbi-input-text', list: lista, placeholder: _('p. ej. TikTok') });
		const desde = E('input', { type: 'time', class: 'cbi-input-text', value: '00:00' });
		const hasta = E('input', { type: 'time', class: 'cbi-input-text', value: '00:00' });
		const dias = DIAS.map((n, i) => E('input', { type: 'checkbox', checked: '', value: i }));
		const horario = r => (r.desde == r.hasta ? _('todo el día') : r.desde + '–' + r.hasta) + ' · ' +
			(r.dias.length == 7 ? _('todos los días') : r.dias.map(i => DIAS[i]).join(' '));
		const reglas = aj.reglas.map(r => E('tr', { class: 'tr' }, [
			td(E('strong', {}, r.nombre)), td(T(r.app)), td(horario(r)),
			td(r.activa === false ? badge(_('desactivada'), '#8b8d98') : r.ahora ? badge(_('bloqueando ahora'), '#e5484d') : badge(_('fuera de horario'), '#30a46c')),
			td(r.rechazados ? _('%d paquetes').format(r.rechazados) : '—', true),
			td(E('div', { class: 'zf-acc', style: 'margin:0' }, [
				E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => rReglaGuardar(Object.assign({}, r, { activa: r.activa === false })).then(x => this.trasGuardar(x))) },
					r.activa === false ? _('Activar') : _('Desactivar')),
				E('button', { class: 'btn cbi-button cbi-button-negative', click: ui.createHandlerFn(this, () => {
					if (!confirm(_('¿Borrar esta regla?'))) return;
					return rReglaBorrar(r.id).then(x => this.trasGuardar(x));
				}) }, _('Borrar'))]))
		]));
		const secReglas = E('div', { class: 'zf-sec' }, [
			E('h3', {}, _('Bloquear aplicaciones por cliente y horario')),
			aj.error_bloqueo ? E('div', { class: 'alert-message warning' }, _('Error de nftables: %s').format(aj.error_bloqueo)) : '',
			E('p', { class: 'zf-nota' }, _('El router aprende las IPs de cada aplicación de sus consultas DNS y conexiones, y rechaza el tráfico del cliente hacia ellas en ese horario. Algunas aplicaciones comparten servidores (p. ej. Instagram y WhatsApp usan los de Meta): bloquear una puede afectar a otra. El acceso al router nunca se bloquea.')),
			E('datalist', { id: lista }, bloqueables.map(a => E('option', { value: a.app }, T(a.app) != a.app ? T(a.app) : null))),
			this.tabla('reglas', [{ t: _('Cliente') }, { t: _('Aplicación') }, { t: _('Horario') }, { t: _('Estado') }, { t: _('Rechazados'), o: true }, { t: '' }], {}, reglas, _('Sin reglas')),
			E('div', { class: 'zf-form' }, [
				E('label', {}, [_('Cliente'), selCli]),
				E('label', {}, [_('Aplicación'), app]),
				E('label', {}, [_('Desde'), desde]),
				E('label', {}, [_('Hasta'), hasta]),
				E('label', {}, [_('Días'), E('div', { class: 'zf-dias' }, dias.map((c, i) => E('label', {}, [c, DIAS[i]])))]),
				E('button', { class: 'btn cbi-button-add', click: ui.createHandlerFn(this, () => {
					if (!bloqueables.some(a => a.app == app.value.trim())) { ui.addNotification(null, E('p', {}, _('Elige una aplicación de la lista.')), 'warning'); app.focus(); return; }
					const ds = dias.filter(c => c.checked).map(c => +c.value);
					if (!ds.length) { ui.addNotification(null, E('p', {}, _('Marca al menos un día.')), 'warning'); return; }
					return rReglaGuardar({ cliente: selCli.value, app: app.value.trim(), desde: desde.value || '00:00', hasta: hasta.value || '00:00', dias: ds })
						.then(x => this.trasGuardar(x));
				}) }, _('Añadir regla'))]),
			E('p', { class: 'zf-nota' }, _('«Desde» igual a «hasta» = todo el día. Si «hasta» es menor que «desde», la regla cruza la medianoche (p. ej. 22:00–07:00).'))
		]);
		// --- avisos ---
		const a = aj.avisos;
		const ntfy = E('input', { type: 'url', class: 'cbi-input-text', value: a.ntfy ?? '', placeholder: 'https://ntfy.sh/mi-tema-secreto' });
		const tok = E('input', { type: 'text', class: 'cbi-input-text', value: a.tg_token ?? '', placeholder: '123456:ABC…', autocomplete: 'off' });
		const chat = E('input', { type: 'text', class: 'cbi-input-text', value: a.tg_chat ?? '', placeholder: '-100…' });
		const chks = [['nuevo_equipo', _('Equipo nuevo en la red')], ['vigilados', _('Equipos vigilados que salen a internet')],
			['dns_externo', _('Equipos que usan su propio DNS')], ['app_nueva', _('Un cliente usa una aplicación por primera vez')]]
			.map(([k, txt]) => ({ k, el: E('input', { type: 'checkbox', checked: a[k] ? '' : null }), txt }));
		const gb = E('input', { type: 'number', class: 'cbi-input-text', min: 0, max: 1000, step: 1, value: a.consumo_gb_hora ?? 0, style: 'max-width:7em' });
		const datosAvisos = () => {
			const o = { ntfy: ntfy.value.trim(), tg_token: tok.value.trim(), tg_chat: chat.value.trim(), consumo_gb_hora: Math.max(0, Math.floor(+gb.value || 0)) };
			chks.forEach(c => o[c.k] = c.el.checked);
			return o;
		};
		const secAvisos = E('div', { class: 'zf-sec' }, [
			E('h3', {}, _('Avisos al móvil')),
			E('p', { class: 'zf-nota' }, _('ntfy: instala la app ntfy, suscríbete a un tema con un nombre difícil de adivinar y pega aquí su dirección. Telegram: crea un bot con @BotFather y pon su token y tu chat_id. Como mucho se envían 10 avisos cada 10 minutos.')),
			E('div', { class: 'zf-form' }, [
				E('label', {}, [_('Dirección de ntfy'), ntfy]),
				E('label', {}, [_('Token del bot de Telegram'), tok]),
				E('label', {}, [_('chat_id de Telegram'), chat])]),
			E('div', { class: 'zf-form', style: 'flex-direction:column;align-items:flex-start' }, [
				...chks.map(c => E('label', { class: 'zf-chk' }, [c.el, c.txt])),
				E('label', { class: 'zf-chk' }, [_('Avisar si un cliente pasa de'), gb, _('GB en una hora (0 = no)')])]),
			E('div', { class: 'zf-acc' }, [
				E('button', { class: 'btn cbi-button-save', click: ui.createHandlerFn(this, () => rGuardarAvisos(datosAvisos()).then(x => this.trasGuardar(x))) }, _('Guardar')),
				E('button', { class: 'btn cbi-button', click: ui.createHandlerFn(this, () => rGuardarAvisos(datosAvisos()).then(() => rProbarAviso()).then(x =>
					ui.addNotification(null, E('p', {}, x.ok ? _('Aviso de prueba enviado. Si no llega, revisa la dirección o el token.') : _('No hay ningún destino configurado.')), x.ok ? 'info' : 'warning'))) },
					_('Guardar y enviar prueba'))])
		]);
		// --- firmas propias ---
		const extra = Object.entries(aj.extra ?? {});
		const secFirmas = E('div', { class: 'zf-sec' }, [
			E('h3', {}, _('Firmas propias')),
			E('p', { class: 'zf-nota' }, _('Lo que has asignado desde «Sin clasificar» (archivo /etc/flujos/firmas-extra.json).')),
			this.tabla('firmas', [{ t: _('Aplicación') }, { t: _('Categoría') }, { t: _('Dominios e IPs') }], {},
				extra.map(([nom, def]) => E('tr', { class: 'tr' }, [td(E('strong', {}, nom)), td(T(def.c ?? 'Otros')),
					td(E('div', { style: 'display:flex;flex-wrap:wrap;gap:.3rem .6rem' }, [...(def.d ?? []), ...(def.cidr ?? [])].map(v => E('span', { style: 'white-space:nowrap' }, [
						E('code', {}, v), ' ',
						E('a', { href: '#', title: _('Quitar'), click: ui.createHandlerFn(this, ev => { ev.preventDefault(); return rDesasignar(nom, v).then(x => this.trasGuardar(x)); }) }, '✕')]))))])),
				_('Ninguna todavía'))
		]);
		// --- equipos con DNS propio y vigilados ---
		const dnsx = clientes.filter(c => c.dnsext), vig = clientes.filter(c => c.vigilado);
		const secSeg = E('div', { class: 'zf-sec' }, [
			E('h3', {}, _('Seguridad')),
			E('p', { class: 'zf-nota' }, _('Equipos que resuelven nombres sin pasar por el DNS del router (se saltan cualquier filtrado por DNS), y equipos vigilados. Para vigilar uno, ábrelo en la pestaña Clientes.')),
			this.tabla('seg', [{ t: _('Cliente') }, { t: _('Qué') }, { t: _('Detalle') }, { t: _('Cuándo') }], {}, [
				...dnsx.map(c => E('tr', { class: 'tr' }, [td(c.nombre), td(badge(_('DNS propio'), '#f76b15')), td(T(c.dnsext.tipo) + ' → ' + c.dnsext.dest), td(hace(c.dnsext.t))])),
				...vig.map(c => E('tr', { class: 'tr' }, [td(c.nombre), td(badge(_('vigilado'), '#8e4ec6')),
					td(c.vigsal ? _('última salida a internet: %s').format(c.vigsal.dest) : _('sin salidas a internet')), td(c.vigsal ? hace(c.vigsal.t) : '—')]))
			], _('Nada que señalar'))
		]);
		this.reglaCliente = null;
		return E('div', {}, [secReglas, secAvisos, secFirmas, secSeg,
			E('p', { class: 'zf-nota' }, _('Esta pestaña no se actualiza sola, para no borrar lo que estés escribiendo.'))]);
	},

	trasGuardar(x) {
		if (x?.error) ui.addNotification(null, E('p', {}, T(x.error)), 'warning');
		return this.refrescar(true);
	},

	cargarTab() {
		const base = [rResumen()];
		const extra = {
			apps: [rApps(), rLinea()], clientes: [rClientes(), rLinea()], vivo: [rActivos()],
			eventos: [rEventos()], sin: [rSinClas()], historial: [rHistorial()], avisos: [rAvisos()],
			control: [rAjustes(), rClientes()]
		}[this.tab];
		return Promise.all([...base, ...extra]).then(r => {
			const d = { resumen: r[0] };
			r.forEach((x, i) => { if (!L.isObject(x)) throw new Error(_('Respuesta inválida en la llamada %d').format(i)); });
			if (this.tab == 'apps') { d.apps = r[1]; d.linea = r[2]; }
			if (this.tab == 'clientes') { d.clientes = r[1]; d.linea = r[2]; }
			if (this.tab == 'vivo') d.activos = r[1];
			if (this.tab == 'eventos') d.eventos = r[1];
			if (this.tab == 'sin') d.sin = r[1];
			if (this.tab == 'historial') d.historial = r[1];
			if (this.tab == 'avisos') d.avisos = r[1];
			if (this.tab == 'control') { d.ajustes = r[1]; d.clientes = r[2]; }
			d.tab = this.tab;
			return d;
		});
	},

	pintar(d) {
		if (!d || !this.cont || d.tab != this.tab) return;   // d.tab distinto: llegó tarde, de otra pestaña
		this.ultimo = d;
		const cuerpo = { apps: this.vApps, clientes: this.vClientes, vivo: this.vVivo, eventos: this.vEventos, sin: this.vSin,
			historial: this.vHistorial, avisos: this.vAvisos, control: this.vControl }[this.tab].call(this, d);
		const foco = !!document.activeElement && this.cont.contains(document.activeElement) && document.activeElement.type == 'search';
		dom.content(this.cont, [this.avisoMemoria(d.resumen), this.kpis(d.resumen), this.pestañas(), this.herramientas(), cuerpo]);
		if (foco) { const i = this.cont.querySelector('input[type=search]'); i.focus(); i.setSelectionRange(i.value.length, i.value.length); }
	},

	refrescar(forzar) {
		if (!forzar && this.tab == 'control') return Promise.resolve();
		return this.cargarTab().then(d => {
			const abiertoCli = this.tab == 'clientes' && this.detalle && this.abiertos[this.detalle.id];
			return (abiertoCli ? rCliente(this.detalle.id).then(x => { this.detalle = x; }) : Promise.resolve()).then(() => this.pintar(d));
		}).catch(e => this.error(e));
	},

	error(e) {
		const msg = String(e?.message ?? e);
		const permiso = /code 6|Permission denied/.test(msg);
		const falta = /code 4|code 3|Not found|Method not found/.test(msg);
		dom.content(this.cont, E('div', { class: 'alert-message warning' }, [
			E('strong', {}, permiso ? _('Tu sesión no tiene permiso para ver los flujos.')
				: falta ? _('El servicio flujos no está en marcha.') : _('El servicio flujos no responde.')),
			E('p', {}, permiso ? _('Cierra sesión en LuCI y vuelve a entrar: los permisos de una aplicación recién instalada se cargan al iniciar sesión.')
				: falta ? _('Inícialo en Sistema › Arranque (servicio «flujos»).') : ''),
			E('p', { class: 'zf-sub' }, msg)
		]));
	},

	render(data) {
		this.cont = E('div');
		const vista = E('div', {}, [
			E('style', {}, CSS),
			E('h2', {}, _('Flujos de red')),
			E('div', { class: 'cbi-map-descr' }, _('Qué aplicación usa cada equipo de la red, sin inspeccionar el contenido. Todo se guarda en la memoria del router.')),
			this.cont
		]);
		if (!data[0]) {
			this.error(data[1]);
			return vista;
		}
		this.refrescar();
		poll.add(() => this.refrescar(), 10);
		return vista;
	},

	handleSave: null, handleSaveApply: null, handleReset: null
});
