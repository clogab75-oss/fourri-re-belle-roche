/* Partenariat (utilisateur connecté) : demander un partenariat pour son entreprise,
   puis, une fois accepté, demander des codes de réduction (acceptés contre de l'argent RP). */
import { h, icon, loading, empty, toast, busy, btn, field, openModal, confirmDialog } from './ui.js';
import * as api from './api.js';
import { money, dateOnly } from './format.js';

const SCOPE = { tous: 'Fourrière et vente', fourriere: 'Fourrière uniquement', vente: 'Vente uniquement' };
const PSTATE = { en_attente: ['En attente', 'amber'], acceptee: ['Partenaire', 'green'], refusee: ['Refusé', 'red'], annulee: ['Annulé', 'gray'], terminee: ['Terminé', 'gray'] };
const RSTATE = { en_attente: ['En attente', 'amber'], acceptee: ['Accepté — paiement attendu', 'violet'], payee: ['Actif', 'green'], refusee: ['Refusé', 'red'], annulee: ['Annulé', 'gray'] };
const CSTATE = { actif: ['Actif', 'green'], desactive: ['Désactivé', 'gray'], expire: ['Expiré', 'red'], epuise: ['Épuisé', 'amber'] };
const tag = ([label, tone]) => h('span', { class: `badge ${tone}` }, label);

function codeRequestModal(partnership, onDone) {
  const pct = h('input', { class: 'input', id: 'rq-pct', type: 'number', min: '1', max: '100', step: '1', value: '20', required: true });
  const scope = h('select', { class: 'input', id: 'rq-scope' }, Object.entries(SCOPE).map(([k, l]) => h('option', { value: k }, l)));
  const amount = h('input', { class: 'input', id: 'rq-amount', type: 'number', min: '0', step: '1', placeholder: 'Ex. 5000', required: true });
  const code = h('input', { class: 'input code-input', id: 'rq-code', maxlength: '24', autocomplete: 'off', spellcheck: 'false', placeholder: 'Facultatif (ex. GARAGE20)' });
  const reason = h('textarea', { class: 'input', id: 'rq-reason', rows: '3', maxlength: '500', placeholder: 'À qui comptez-vous donner ce code ? Pourquoi ?' });
  const go = btn('Envoyer la demande', { onClick: () => busy(go, async () => {
    if (amount.value === '') throw new Error('Indiquez le montant en argent RP que vous proposez.');
    await api.requestPartnerCode({ partnershipId: partnership.id, percent: Number(pct.value), scope: scope.value, amount: Number(amount.value), code: code.value.trim(), reason: reason.value.trim() });
    toast('Demande envoyée. L\'administrateur vous répondra ici.', 'ok'); m.close(); onDone();
  }) });
  const m = openModal({ title: `Code de réduction — ${partnership.company_name}`, wide: true, body: h('div', { class: 'stack' },
    h('p', { class: 'muted' }, 'Proposez une réduction et le montant en argent RP que vous êtes prêt à payer. Le code ne sera actif qu\'après acceptation puis paiement.'),
    h('div', { class: 'form-grid' }, field('Réduction (%)', pct), field('Valable sur', scope), field('Montant proposé (argent RP)', amount), field('Code souhaité', code, 'Lettres, chiffres, tirets (3 à 24). Sinon l\'administrateur en choisit un.'),
      h('div', { class: 'full' }, field('Précisions', reason)))),
    actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
}

export default async function partnersPage() {
  const root = h('div', { class: 'stack-lg' }, loading());

  /* ---------- Formulaire de demande de partenariat ---------- */
  const company = h('input', { class: 'input', id: 'pt-company', maxlength: '80', autocomplete: 'off', required: true, placeholder: 'Ex. Garage Dupuis' });
  const activity = h('input', { class: 'input', id: 'pt-activity', maxlength: '100', autocomplete: 'off', required: true, placeholder: 'Ex. Mécanique, taxi, concession…' });
  const contact = h('input', { class: 'input', id: 'pt-contact', maxlength: '60', autocomplete: 'off', placeholder: 'Téléphone RP (facultatif)' });
  const plans = h('textarea', { class: 'input', id: 'pt-plans', rows: '5', maxlength: '2000', required: true, placeholder: 'Que comptez-vous faire avec ce partenariat ? Ce que vous apportez, ce que vous attendez de la fourrière…' });
  const submit = h('button', { class: 'btn', type: 'submit' }, icon('send'), 'Envoyer la demande');
  const form = h('form', { class: 'card card-pad stack', onSubmit: (e) => { e.preventDefault(); busy(submit, async () => {
    await api.submitPartnership({ company: company.value, activity: activity.value, plans: plans.value, contact: contact.value });
    toast('Demande envoyée. Vous serez notifié de la réponse.', 'ok'); company.value = activity.value = contact.value = plans.value = ''; await load();
  }); } },
    h('h2', { class: 'card-title' }, 'Demander un partenariat'),
    h('p', { class: 'muted' }, 'Réservé aux gérants d\'entreprise. Une fois votre partenariat accepté, vous pourrez demander des codes de réduction.'),
    h('div', { class: 'form-grid' }, field("Nom de l'entreprise", company), field("Type d'activité", activity), h('div', { class: 'full' }, field('Ce que vous comptez faire', plans)), field('Contact', contact)),
    h('div', {}, submit));

  const el = h('div', { class: 'container page', style: { maxWidth: '980px' } }, h('div', { class: 'stack-lg' },
    h('div', { class: 'page-head' }, h('div', {}, h('h1', { style: { fontSize: 'clamp(1.8rem,4vw,2.4rem)' } }, 'Partenariat'), h('p', {}, 'Faites de votre entreprise une partenaire de la fourrière.'))),
    form, root));

  let pagesBy = {};
  async function load() {
    const [ps, reqs, uses, pages] = await Promise.all([api.myPartnerships(), api.myCodeRequests(), api.myCodeUses().catch(() => []), api.partnerPages().catch(() => [])]);
    const usesBy = Object.fromEntries(uses.map((u) => [u.request_id, u]));
    pagesBy = Object.fromEntries(pages.map((g) => [g.partnership_id, g]));
    root.replaceChildren(ps.length ? h('section', { class: 'stack' }, h('h2', {}, 'Mes entreprises'), ...ps.map((p) => card(p, reqs.filter((r) => r.partnership_id === p.id), usesBy)))
      : empty('Aucune demande pour le moment', 'Remplissez le formulaire ci-dessus pour proposer un partenariat.'));
  }

  function card(p, reqs, usesBy) {
    const accepted = p.status === 'acceptee';
    return h('article', { class: 'card card-pad stack' },
      h('div', { class: 'row between' }, h('div', {}, h('h3', {}, p.company_name), h('div', { class: 'muted small' }, `${p.activity} · demandé le ${dateOnly(p.created_at)}`)), tag(PSTATE[p.status] || [p.status, 'gray'])),
      h('p', { style: { whiteSpace: 'pre-wrap' } }, p.plans),
      p.admin_note ? h('div', { class: 'banner' }, icon('alert'), h('div', {}, h('strong', {}, 'Message de l\'administrateur : '), p.admin_note)) : null,
      h('div', { class: 'row', style: { gap: '8px' } },
        p.status === 'en_attente' ? btn('Annuler la demande', { kind: 'secondary', sm: true, onClick: async () => { if (await confirmDialog({ title: 'Annuler cette demande ?', message: p.company_name, confirmLabel: 'Annuler la demande', danger: true })) { try { await api.cancelPartnership(p.id); toast('Demande annulée.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); } } } }) : null,
        accepted ? h('a', { class: 'btn secondary sm', href: '#/partenariat/page/' + p.id }, icon('image'), 'Ma page publique') : null,
        accepted ? btn('Discuter avec l\'administrateur', { sm: true, kind: 'secondary', ic: 'message', onClick: async () => { try { const cid = await api.openPartnerConversation(p.id); location.hash = '#/messages/' + cid; } catch (e) { toast(e.message, 'error'); } } }) : null,
        accepted && p.codes_allowed ? btn('Demander un code de réduction', { ic: 'ticket', sm: true, onClick: () => codeRequestModal(p, load) }) : null),
      accepted ? pageStatus(pagesBy[p.id]) : null,
      accepted && !p.codes_allowed ? h('p', { class: 'muted small' }, 'Les codes de réduction ne sont pas activés pour votre entreprise pour le moment. Si vous en souhaitez, demandez-le à l\'administrateur dans la conversation.') : null,
      reqs.length ? h('div', { class: 'stack' }, h('h4', {}, 'Mes codes de réduction'), h('div', { class: 'table-wrap' }, h('table', { class: 'table stackable' },
        h('thead', {}, h('tr', {}, ['Code', 'Réduction', 'Montant RP', 'Statut', 'Utilisations', ''].map((t) => h('th', {}, t)))),
        h('tbody', {}, reqs.map((r) => reqRow(r, usesBy[r.id])))))) : null);
  }

  function pageStatus(g) {
    const state = !g ? ['Non publiée', 'gray'] : g.hidden_by_admin ? ['Masquée par l\'administrateur', 'red'] : g.published ? ['Publiée', 'green'] : ['Non publiée', 'gray'];
    return h('div', { class: 'row', style: { gap: '8px' } }, h('span', { class: 'muted small' }, 'Page publique :'), tag(state),
      g && g.published && !g.hidden_by_admin ? h('a', { href: '#/partenaires/' + g.partnership_id, class: 'small' }, 'Voir la page') : null);
  }

  function reqRow(r, u) {
    const amount = r.final_amount ?? r.proposed_amount;
    const showCode = r.status === 'payee' && r.code;
    return h('tr', {},
      h('td', { 'data-label': 'Code' }, showCode ? h('strong', { class: 'num' }, r.code) : (r.status === 'acceptee' ? 'Après paiement' : (r.wanted_code || '—'))),
      h('td', { 'data-label': 'Réduction' }, `−${r.percent} % · ${SCOPE[r.scope]}`),
      h('td', { 'data-label': 'Montant RP', class: 'num' }, money(amount)),
      h('td', { 'data-label': 'Statut' }, tag(RSTATE[r.status] || [r.status, 'gray']), r.status === 'payee' && u && u.state ? h('span', { style: { marginLeft: '6px' } }, tag(CSTATE[u.state] || [u.state, 'gray'])) : null,
        r.admin_note ? h('div', { class: 'muted small' }, r.admin_note) : null),
      h('td', { 'data-label': 'Utilisations' }, u ? `${u.used_count} utilisé${u.used_count > 1 ? 's' : ''} (${u.uses} en tout)` : '—'),
      h('td', { class: 'actions', 'data-label': '' }, h('div', { class: 'row', style: { justifyContent: 'flex-end', gap: '6px' } },
        showCode ? btn('Copier', { sm: true, kind: 'secondary', ic: 'copy', onClick: async () => { try { await navigator.clipboard.writeText(r.code); toast('Code copié.', 'ok'); } catch { toast(r.code, 'info'); } } }) : null,
        r.status === 'acceptee' ? h('span', { class: 'muted small' }, `Réglez ${money(amount)} à l'administrateur`) : null,
        r.status === 'en_attente' ? btn('Annuler', { sm: true, kind: 'ghost', onClick: async () => { try { await api.cancelCodeRequest(r.id); toast('Demande annulée.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); } } }) : null)));
  }

  await load().catch((e) => root.replaceChildren(empty('Impossible de charger vos demandes', e.message)));
  const timer = setInterval(() => load().catch(() => {}), 30000);
  const un = api.watch([{ table: 'partnerships', filter: `applicant_id=eq.${api.state.profile.id}` }, { table: 'partner_code_requests', filter: `requester_id=eq.${api.state.profile.id}` }], () => load().catch(() => {}), 600);
  return { el, destroy: () => { clearInterval(timer); un(); } };
}
