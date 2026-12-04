/* Partenariats (administrateur uniquement) : accepter / refuser les demandes,
   accepter les codes de réduction contre de l'argent RP, confirmer le paiement, mettre fin à un partenariat. */
import { h, icon, loading, empty, toast, busy, btn, field, openModal, confirmDialog } from './ui.js';
import * as api from './api.js';
import { adminLayout, pageHead } from './layout.js';
import { money, dt, dateOnly } from './format.js';

const SCOPE = { tous: 'Fourrière et vente', fourriere: 'Fourrière uniquement', vente: 'Vente uniquement' };
const PSTATE = { en_attente: ['En attente', 'amber'], acceptee: ['Partenaire', 'green'], refusee: ['Refusé', 'red'], annulee: ['Annulé', 'gray'], terminee: ['Terminé', 'gray'] };
const RSTATE = { en_attente: ['En attente', 'amber'], acceptee: ['Paiement attendu', 'violet'], payee: ['Payé · actif', 'green'], refusee: ['Refusé', 'red'], annulee: ['Annulé', 'gray'] };
const tag = ([label, tone]) => h('span', { class: `badge ${tone}` }, label);
const ALPHA = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const generate = () => 'PART-' + Array.from(crypto.getRandomValues(new Uint32Array(5)), (n) => ALPHA[n % ALPHA.length]).join('');

function noteModal({ title, message, confirmLabel, danger, onConfirm }) {
  const note = h('textarea', { class: 'input', id: 'nt-note', rows: '3', maxlength: '500', placeholder: 'Message pour la personne (facultatif)' });
  const go = btn(confirmLabel, { kind: danger ? 'danger' : '', onClick: () => busy(go, async () => { await onConfirm(note.value.trim()); m.close(); }) });
  const m = openModal({ title, body: h('div', { class: 'stack' }, message ? h('p', {}, message) : null, field('Message', note)), actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
}

/* Acceptation d'un partenariat : l'administrateur choisit si l'entreprise peut demander des codes de réduction. */
function acceptPartnershipModal(p, onDone) {
  const allow = h('input', { id: 'ap-allow', type: 'checkbox' });
  const note = h('textarea', { class: 'input', id: 'ap-note', rows: '3', maxlength: '500', placeholder: 'Message pour le partenaire (facultatif)' });
  const go = btn('Accepter le partenariat', { onClick: () => busy(go, async () => {
    await api.decidePartnership(p.id, true, note.value.trim(), allow.checked);
    toast('Partenariat accepté. Une conversation est ouverte avec le partenaire.', 'ok'); m.close(); onDone();
  }) });
  const m = openModal({ title: `Accepter « ${p.company_name} » ?`, body: h('div', { class: 'stack' },
    h('p', {}, 'Une conversation s\'ouvre automatiquement entre vous et le partenaire, et il pourra créer sa page publique.'),
    h('label', { class: 'check' }, allow, h('span', {}, h('strong', {}, 'Autoriser les demandes de codes de réduction'), h('span', { class: 'muted' }, ' — modifiable plus tard.'))),
    field('Message', note)), actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
}

function acceptCodeModal(r, company, onDone) {
  const code = h('input', { class: 'input code-input', id: 'ac-code', maxlength: '24', autocomplete: 'off', spellcheck: 'false', value: r.wanted_code || '', placeholder: 'Ex. GARAGE20' });
  const amount = h('input', { class: 'input', id: 'ac-amount', type: 'number', min: '0', step: '1', value: String(r.proposed_amount) });
  const max = h('input', { class: 'input', id: 'ac-max', type: 'number', min: '1', step: '1', placeholder: 'Illimité' });
  const exp = h('input', { class: 'input', id: 'ac-exp', type: 'datetime-local' });
  const once = h('input', { id: 'ac-once', type: 'checkbox', checked: true });
  const note = h('input', { class: 'input', id: 'ac-note', maxlength: '500', placeholder: 'Message pour le partenaire (facultatif)' });
  const go = btn('Accepter la demande', { onClick: () => busy(go, async () => {
    await api.acceptCodeRequest(r.id, { code: code.value.trim(), amount: amount.value === '' ? null : Number(amount.value), maxUses: max.value ? Number(max.value) : null, expiresAt: exp.value ? new Date(exp.value).toISOString() : null, once: once.checked, note: note.value.trim() });
    toast('Demande acceptée : le code sera actif après confirmation du paiement.', 'ok'); m.close(); onDone();
  }) });
  const m = openModal({ title: `Accepter le code de ${company}`, wide: true, body: h('div', { class: 'stack' },
    h('p', {}, `−${r.percent} % · ${SCOPE[r.scope]} · ${money(r.proposed_amount)} proposés par ${r.requester_name}.`),
    r.reason ? h('p', { class: 'muted' }, r.reason) : null,
    h('div', { class: 'form-grid' },
      h('div', { class: 'field' }, h('label', { for: 'ac-code' }, 'Code'), h('div', { class: 'row', style: { flexWrap: 'nowrap', gap: '8px' } }, code, btn('Générer', { kind: 'secondary', ic: 'refresh', onClick: () => { code.value = generate(); } })), h('span', { class: 'hint' }, 'Vide = généré à partir du nom de l\'entreprise.')),
      field('Montant à payer (argent RP)', amount, 'Vous pouvez le modifier avant d\'accepter.'),
      field('Nombre d\'utilisations maximum', max, 'Vide = illimité.'), field('Fin de validité', exp, 'Vide = sans limite de date.'),
      h('div', { class: 'full' }, field('Message', note))),
    h('label', { class: 'check' }, once, h('span', {}, h('strong', {}, 'Une seule fois par personne'))),
    h('div', { class: 'banner' }, icon('alert'), h('div', {}, 'Le code est créé mais reste inactif tant que vous n\'avez pas cliqué sur « Paiement reçu ».'))),
    actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
}

export default async function adminPartnersPage() {
  const box = h('div', { class: 'stack-lg' }, loading());
  const el = adminLayout('partners', pageHead('Partenariats', 'Demandes de partenariat des entreprises, et codes de réduction accordés contre de l\'argent RP.'), box);

  const section = (title, sub, ...kids) => h('section', { class: 'stack' }, h('h2', {}, title), sub ? h('p', { class: 'muted' }, sub) : null, ...kids);

  async function load() {
    const [ps, reqs, pages] = await Promise.all([api.allPartnerships(), api.allCodeRequests(), api.partnerPages().catch(() => [])]);
    const pageBy = Object.fromEntries(pages.map((g) => [g.partnership_id, g]));
    const byId = Object.fromEntries(ps.map((p) => [p.id, p]));
    const name = (r) => byId[r.partnership_id]?.company_name || '—';
    const pending = ps.filter((p) => p.status === 'en_attente');
    const active = ps.filter((p) => p.status === 'acceptee');
    const codePending = reqs.filter((r) => r.status === 'en_attente');
    const codeUnpaid = reqs.filter((r) => r.status === 'acceptee');
    const history = [...ps.filter((p) => !['en_attente', 'acceptee'].includes(p.status)).map((p) => ({ t: p.decided_at || p.created_at, label: `Partenariat « ${p.company_name} »`, who: p.applicant_name, st: PSTATE[p.status] })),
      ...reqs.filter((r) => ['payee', 'refusee', 'annulee'].includes(r.status)).map((r) => ({ t: r.paid_at || r.decided_at || r.created_at, label: `Code ${r.code || r.wanted_code || ''} (−${r.percent} %) — ${name(r)}`, who: r.requester_name, st: RSTATE[r.status], amount: r.final_amount ?? r.proposed_amount }))]
      .sort((a, b) => new Date(b.t) - new Date(a.t)).slice(0, 40);

    const refusePartnership = (p) => noteModal({ title: `Refuser « ${p.company_name} » ?`, message: 'La personne sera notifiée.', confirmLabel: 'Refuser', danger: true, onConfirm: async (n) => { await api.decidePartnership(p.id, false, n); toast('Demande refusée.', 'ok'); await load(); } });
    const acceptPartnership = (p) => acceptPartnershipModal(p, load);

    box.replaceChildren(
      section(`Demandes de partenariat (${pending.length})`, null, pending.length ? h('div', { class: 'stack' }, pending.map((p) => h('article', { class: 'card card-pad stack' },
        h('div', { class: 'row between' }, h('div', {}, h('h3', {}, p.company_name), h('div', { class: 'muted small' }, `${p.activity} · par ${p.applicant_name} · ${dt(p.created_at)}${p.contact_rp ? ' · ' + p.contact_rp : ''}`)), tag(PSTATE.en_attente)),
        h('p', { style: { whiteSpace: 'pre-wrap' } }, p.plans),
        h('div', { class: 'row', style: { gap: '8px' } }, btn('Accepter', { ic: 'check', sm: true, onClick: () => acceptPartnership(p) }), btn('Refuser', { kind: 'danger', sm: true, onClick: () => refusePartnership(p) }))))) : empty('Aucune demande en attente', 'Les nouvelles demandes apparaîtront ici.')),

      section(`Codes de réduction à traiter (${codePending.length + codeUnpaid.length})`, 'Acceptez une demande, puis cliquez sur « Paiement reçu » quand l\'argent RP a été remis : le code devient alors actif.',
        codePending.length + codeUnpaid.length ? h('section', { class: 'card' }, h('div', { class: 'table-wrap' }, h('table', { class: 'table stackable' },
          h('thead', {}, h('tr', {}, ['Entreprise', 'Demandé par', 'Réduction', 'Montant RP', 'Statut', ''].map((t) => h('th', {}, t)))),
          h('tbody', {}, [...codePending, ...codeUnpaid].map((r) => h('tr', {},
            h('td', { 'data-label': 'Entreprise' }, h('strong', {}, name(r)), r.reason ? h('div', { class: 'muted small' }, r.reason) : null),
            h('td', { 'data-label': 'Demandé par' }, r.requester_name, h('div', { class: 'muted small' }, dt(r.created_at))),
            h('td', { 'data-label': 'Réduction' }, `−${r.percent} % · ${SCOPE[r.scope]}`, r.code || r.wanted_code ? h('div', { class: 'muted small' }, `Code ${r.code || r.wanted_code}`) : null),
            h('td', { 'data-label': 'Montant RP', class: 'num' }, money(r.final_amount ?? r.proposed_amount)),
            h('td', { 'data-label': 'Statut' }, tag(RSTATE[r.status])),
            h('td', { class: 'actions', 'data-label': '' }, h('div', { class: 'row', style: { justifyContent: 'flex-end', gap: '6px' } },
              r.status === 'en_attente' ? btn('Accepter', { sm: true, ic: 'check', onClick: () => acceptCodeModal(r, name(r), load) }) : null,
              r.status === 'acceptee' ? btn('Paiement reçu', { sm: true, ic: 'check', onClick: async () => { if (await confirmDialog({ title: 'Paiement reçu ?', message: `${money(r.final_amount)} de ${name(r)}. Le code ${r.code} sera activé.`, confirmLabel: 'Activer le code' })) { try { await api.confirmCodePayment(r.id); toast(`Code ${r.code} activé.`, 'ok'); await load(); } catch (e) { toast(e.message, 'error'); } } } }) : null,
              btn(r.status === 'acceptee' ? 'Annuler' : 'Refuser', { sm: true, kind: 'danger', onClick: () => noteModal({ title: r.status === 'acceptee' ? 'Annuler cette demande ?' : 'Refuser cette demande ?', message: r.status === 'acceptee' ? 'Le code non activé sera supprimé.' : null, confirmLabel: r.status === 'acceptee' ? 'Annuler la demande' : 'Refuser', danger: true, onConfirm: async (n) => { await api.refuseCodeRequest(r.id, n); toast('Demande refusée.', 'ok'); await load(); } }) })))))))))
          : empty('Aucun code à traiter', 'Les demandes des partenaires apparaîtront ici.')),

      section(`Partenaires actifs (${active.length})`, 'Pour chaque partenaire : autorisez ou non les codes de réduction, discutez avec lui, ou masquez sa page publique.', active.length ? h('section', { class: 'card' }, h('div', { class: 'table-wrap' }, h('table', { class: 'table stackable' },
        h('thead', {}, h('tr', {}, ['Entreprise', 'Gérant', 'Depuis', 'Codes', 'Page publique', ''].map((t) => h('th', {}, t)))),
        h('tbody', {}, active.map((p) => { const g = pageBy[p.id]; const codes = reqs.filter((r) => r.partnership_id === p.id && r.status === 'payee').map((r) => r.code);
          return h('tr', {},
          h('td', { 'data-label': 'Entreprise' }, h('strong', {}, p.company_name), h('div', { class: 'muted small' }, p.activity)),
          h('td', { 'data-label': 'Gérant' }, p.applicant_name, p.contact_rp ? h('div', { class: 'muted small' }, p.contact_rp) : null),
          h('td', { 'data-label': 'Depuis' }, dateOnly(p.decided_at)),
          h('td', { 'data-label': 'Codes' }, tag(p.codes_allowed ? ['Autorisés', 'green'] : ['Non autorisés', 'gray']), codes.length ? h('div', { class: 'muted small' }, 'Actifs : ' + codes.join(', ')) : null),
          h('td', { 'data-label': 'Page publique' }, !g ? tag(['Aucune', 'gray']) : g.hidden_by_admin ? tag(['Masquée', 'red']) : g.published ? h('a', { href: '#/partenaires/' + p.id }, tag(['Publiée', 'green'])) : tag(['Non publiée', 'gray'])),
          h('td', { class: 'actions', 'data-label': '' }, h('div', { class: 'row', style: { justifyContent: 'flex-end', gap: '6px', flexWrap: 'wrap' } },
            btn('Conversation', { sm: true, kind: 'secondary', ic: 'message', onClick: async () => { try { const cid = await api.openPartnerConversation(p.id); location.hash = '#/messages/' + cid; } catch (e) { toast(e.message, 'error'); } } }),
            btn(p.codes_allowed ? 'Retirer les codes' : 'Autoriser les codes', { sm: true, kind: 'secondary', ic: 'ticket', onClick: async () => { try { await api.setPartnerCodes(p.id, !p.codes_allowed); toast(p.codes_allowed ? 'Codes non autorisés.' : 'Codes autorisés.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); } } }),
            g ? btn(g.hidden_by_admin ? 'Ré-afficher la page' : 'Masquer la page', { sm: true, kind: 'ghost', onClick: async () => { try { await api.hidePartnerPage(p.id, !g.hidden_by_admin); toast(g.hidden_by_admin ? 'Page ré-affichée.' : 'Page masquée.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); } } }) : null,
            btn('Mettre fin', { sm: true, kind: 'danger', onClick: () => noteModal({ title: `Mettre fin au partenariat « ${p.company_name} » ?`, message: 'Ses codes de réduction seront désactivés, ses demandes en cours annulées, sa page retirée et la conversation fermée.', confirmLabel: 'Mettre fin', danger: true, onConfirm: async (n) => { await api.endPartnership(p.id, n); toast('Partenariat terminé.', 'ok'); await load(); } }) })))); })))))
        : empty('Aucun partenaire', 'Acceptez une demande pour créer un partenaire.')),

      history.length ? section('Historique récent', null, h('section', { class: 'card' }, h('div', { class: 'table-wrap' }, h('table', { class: 'table stackable' },
        h('thead', {}, h('tr', {}, ['Date', 'Élément', 'Personne', 'Montant', 'Statut'].map((t) => h('th', {}, t)))),
        h('tbody', {}, history.map((x) => h('tr', {}, h('td', { 'data-label': 'Date' }, dt(x.t)), h('td', { 'data-label': 'Élément' }, x.label), h('td', { 'data-label': 'Personne' }, x.who),
          h('td', { 'data-label': 'Montant', class: 'num' }, x.amount != null ? money(x.amount) : '—'), h('td', { 'data-label': 'Statut' }, tag(x.st || ['—', 'gray']))))))))) : null);
  }

  await load().catch((e) => box.replaceChildren(empty('Impossible de charger les partenariats', e.message)));
  const timer = setInterval(() => load().catch(() => {}), 30000);
  const un = api.watch([{ table: 'partnerships' }, { table: 'partner_code_requests' }], () => load().catch(() => {}), 600);
  return { el, destroy: () => { clearInterval(timer); un(); } };
}
