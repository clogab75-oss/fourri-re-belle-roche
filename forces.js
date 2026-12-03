/* Forces de l'ordre.
   - teamPage : un CHEF gère l'équipe de SON corps (recherche d'un compte déjà inscrit, ajout, retrait).
   - adminForcesPage : l'ADMINISTRATEUR crée les chefs et gère les trois corps. */
import { h, icon, loading, empty, toast, busy, btn, field, openModal, confirmDialog, debounce } from './ui.js';
import * as api from './api.js';
import { adminLayout, pageHead } from './layout.js';
import { dateOnly, rel, CORPS, forceLabel } from './format.js';

const ALPHA = 'abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
const randomPassword = () => Array.from(crypto.getRandomValues(new Uint32Array(12)), (n) => ALPHA[n % ALPHA.length]).join('');
const TONE = { gendarmerie: 'violet', police_nationale: 'navy', police_municipale: 'amber' };

function credentialsModal(title, lines, code) {
  const m = openModal({ title, persistent: true, body: h('div', { class: 'stack' }, ...lines.map((l) => h('p', {}, l)),
    code ? [h('div', { class: 'recovery-box' }, code), h('div', { class: 'banner' }, icon('alert'), h('div', {}, 'Ce code de récupération ne sera plus affiché. Transmettez-le avec le mot de passe à la personne concernée.'))] : null),
    actions: [btn('Fermer', { onClick: () => m.close() })] });
}

/* Fenêtre de recherche d'un compte inscrit (nom OU prénom, 2 lettres minimum).
   renderAction(person, close) renvoie les boutons à afficher à droite de chaque résultat. */
function searchModal({ title, intro, extra, renderAction }) {
  const q = h('input', { class: 'input', id: 'fs-q', type: 'search', placeholder: 'Rechercher un nom ou un prénom (2 lettres minimum)', autocomplete: 'off' });
  const out = h('div', { class: 'stack' }, h('p', { class: 'muted small' }, 'Seuls les comptes clients déjà inscrits apparaissent.'));
  const m = openModal({ title, wide: true, body: h('div', { class: 'stack' }, intro ? h('p', { class: 'muted' }, intro) : null, extra, field('Compte à ajouter', q), out), actions: [btn('Fermer', { kind: 'secondary', onClick: () => m.close() })] });
  q.addEventListener('input', debounce(async () => {
    try {
      if (q.value.trim().length < 2) { out.replaceChildren(h('p', { class: 'muted small' }, 'Seuls les comptes clients déjà inscrits apparaissent.')); return; }
      const list = await api.forceSearch(q.value);
      out.replaceChildren(...(list.length
        ? list.map((p) => h('div', { class: 'row between card card-pad', style: { padding: '10px 14px' } }, h('strong', {}, `${p.prenom} ${p.nom}`), renderAction(p, () => m.close())))
        : [h('p', { class: 'muted' }, 'Aucun compte client trouvé.')]));
    } catch (e) { toast(e.message, 'error'); }
  }, 250));
  setTimeout(() => q.focus(), 50);
  return m;
}

function membersTable(rows, rowActions) {
  return h('section', { class: 'card' }, h('div', { class: 'table-wrap' }, h('table', { class: 'table stackable' },
    h('thead', {}, h('tr', {}, ['Nom', 'Prénom', 'Grade', 'Inscrit le', 'Dernière connexion', ''].map((t) => h('th', {}, t)))),
    h('tbody', {}, rows.map((p) => h('tr', {},
      h('td', { 'data-label': 'Nom' }, h('strong', {}, p.nom)), h('td', { 'data-label': 'Prénom' }, p.prenom),
      h('td', { 'data-label': 'Grade' }, h('span', { class: `badge ${p.grade === 'chef' ? (TONE[p.corps] || 'amber') : ''}` }, forceLabel(p))),
      h('td', { 'data-label': 'Inscrit le' }, dateOnly(p.created_at)),
      h('td', { 'data-label': 'Dernière connexion' }, p.last_seen_at ? rel(p.last_seen_at) : 'Jamais'),
      h('td', { class: 'actions', 'data-label': '' }, h('div', { class: 'row', style: { justifyContent: 'flex-end', gap: '6px' } }, rowActions(p)))))))));
}

/* ------------------------------------------------------------------ */
/*  Chef : l'équipe de son corps                                      */
/* ------------------------------------------------------------------ */
export async function teamPage() {
  const me = api.state.profile; const corps = me.corps;
  const box = h('div', {}, loading());
  const addBtn = h('button', { class: 'btn', type: 'button', onClick: addModal }, icon('plus'), 'Ajouter un agent');
  const el = h('div', { class: 'container page' }, h('div', { class: 'stack-lg' },
    pageHead(corps ? `Équipe — ${CORPS[corps]}` : 'Équipe', 'Ajoutez les membres de votre corps en les recherchant par nom ou prénom : ils doivent déjà avoir un compte sur le site.', corps ? addBtn : null),
    box));

  function addModal() {
    searchModal({ title: `Ajouter un agent — ${CORPS[corps]}`, intro: 'La personne devient membre de votre corps et accède au registre des saisies.',
      renderAction: (p, close) => btn('Ajouter', { sm: true, onClick: async () => { try { await api.forceAddAgent(p.id); toast(`${p.prenom} ${p.nom} a été ajouté.`, 'ok'); close(); await load(); } catch (e) { toast(e.message, 'error'); } } }) });
  }
  async function remove(p) {
    if (!(await confirmDialog({ title: `Retirer ${p.prenom} ${p.nom} ?`, message: 'Ce compte redevient un simple compte client et perd l\'accès aux saisies.', confirmLabel: 'Retirer', danger: true }))) return;
    try { await api.forceRemove(p.id); toast('Membre retiré.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); }
  }
  async function load() {
    const rows = await api.forceMembers();
    box.replaceChildren(rows.length
      ? membersTable(rows, (p) => (p.grade === 'agent' && p.id !== me.id ? btn('Retirer', { sm: true, kind: 'danger', onClick: () => remove(p) }) : null))
      : empty('Aucun membre', 'Ajoutez votre premier agent avec le bouton ci-dessus.'));
  }
  if (!corps) box.replaceChildren(empty('Corps non défini', "Votre compte n'est rattaché à aucun corps : contactez l'administrateur."));
  else await load().catch((e) => box.replaceChildren(empty('Impossible de charger l\'équipe', e.message)));
  const timer = setInterval(() => { if (corps) load().catch(() => {}); }, 30000);
  return { el, destroy: () => clearInterval(timer) };
}

/* ------------------------------------------------------------------ */
/*  Administrateur : les trois corps                                   */
/* ------------------------------------------------------------------ */
export async function adminForcesPage() {
  const box = h('div', { class: 'stack-lg' }, loading());
  const createBtn = h('button', { class: 'btn', type: 'button', onClick: createChiefModal }, icon('plus'), 'Créer un chef');
  const placeBtn = h('button', { class: 'btn secondary', type: 'button', onClick: placeModal }, icon('users'), 'Placer un compte existant');
  const el = adminLayout('forces', pageHead("Forces de l'ordre", 'Créez les chefs de la gendarmerie, de la police nationale et de la police municipale. Chaque chef ajoute ensuite ses propres agents.', createBtn, placeBtn), box);

  function corpsSelect(id, value) { return h('select', { class: 'input', id }, Object.entries(CORPS).map(([k, l]) => h('option', { value: k, selected: k === value }, l))); }

  function createChiefModal() {
    const nom = h('input', { class: 'input', id: 'ch-nom', maxlength: '40', autocomplete: 'off' });
    const prenom = h('input', { class: 'input', id: 'ch-prenom', maxlength: '40', autocomplete: 'off' });
    const pw = h('input', { class: 'input', id: 'ch-pw', type: 'text', autocomplete: 'off', value: randomPassword(), maxlength: '72' });
    const corps = corpsSelect('ch-corps');
    const go = btn('Créer le compte', { onClick: () => busy(go, async () => {
      const r = await api.adminCreateChief(nom.value.trim(), prenom.value.trim(), pw.value, corps.value);
      m.close(); await load();
      credentialsModal('Compte chef créé', [`${prenom.value.trim()} ${nom.value.trim()} — ${CORPS[corps.value]}`, `Mot de passe : ${pw.value}`], r.recovery_code);
    }) });
    const m = openModal({ title: 'Créer un chef', wide: true, body: h('div', { class: 'stack' },
      h('p', { class: 'muted' }, 'Nouveau compte. Pour nommer chef quelqu\'un qui a déjà un compte, utilisez « Placer un compte existant ».'),
      h('div', { class: 'form-grid' }, field('Nom RP', nom), field('Prénom RP', prenom), field('Corps', corps), field('Mot de passe provisoire', pw, 'Généré automatiquement, modifiable.'))),
      actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
  }

  function placeModal() {
    const corps = corpsSelect('pl-corps'); const grade = h('select', { class: 'input', id: 'pl-grade' }, h('option', { value: 'agent' }, 'Agent'), h('option', { value: 'chef' }, 'Chef'));
    const opts = h('div', { class: 'form-grid' }, field('Corps', corps), field('Grade', grade));
    searchModal({ title: 'Placer un compte existant', intro: 'Choisissez le corps et le grade, puis recherchez la personne.', extra: opts,
      renderAction: (p, close) => btn('Placer', { sm: true, onClick: async () => { try { await api.adminSetForceMember(p.id, corps.value, grade.value); toast(`${p.prenom} ${p.nom} : ${grade.value === 'chef' ? 'chef' : 'agent'} (${CORPS[corps.value]}).`, 'ok'); close(); await load(); } catch (e) { toast(e.message, 'error'); } } }) });
  }

  function changeModal(p) {
    const corps = corpsSelect('chg-corps', p.corps); const grade = h('select', { class: 'input', id: 'chg-grade' }, h('option', { value: 'agent', selected: p.grade !== 'chef' }, 'Agent'), h('option', { value: 'chef', selected: p.grade === 'chef' }, 'Chef'));
    const go = btn('Enregistrer', { onClick: () => busy(go, async () => { await api.adminSetForceMember(p.id, corps.value, grade.value); toast('Modifié.', 'ok'); m.close(); await load(); }) });
    const m = openModal({ title: `${p.prenom} ${p.nom}`, body: h('div', { class: 'form-grid' }, field('Corps', corps), field('Grade', grade)), actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
  }
  function resetModal(p) {
    const pw = h('input', { class: 'input', id: 'rp-pw', type: 'text', autocomplete: 'off', value: randomPassword(), maxlength: '72' });
    const go = btn('Réinitialiser', { onClick: () => busy(go, async () => { await api.staffResetPassword(p.id, pw.value); m.close(); credentialsModal('Mot de passe réinitialisé', [`Nouveau mot de passe de ${p.prenom} ${p.nom} :`, pw.value]); }) });
    const m = openModal({ title: 'Réinitialiser le mot de passe', body: field('Nouveau mot de passe', pw, 'Les sessions ouvertes de cette personne seront fermées.'), actions: [btn('Annuler', { kind: 'secondary', onClick: () => m.close() }), go] });
  }
  async function remove(p) {
    if (!(await confirmDialog({ title: `Retirer ${p.prenom} ${p.nom} ?`, message: 'Ce compte redevient un simple compte client.', confirmLabel: 'Retirer', danger: true }))) return;
    try { await api.forceRemove(p.id); toast('Membre retiré.', 'ok'); await load(); } catch (e) { toast(e.message, 'error'); }
  }

  async function load() {
    const rows = await api.forceMembers();
    const sections = [...Object.keys(CORPS), null].map((k) => ({ k, list: rows.filter((r) => (r.corps || null) === k) })).filter((s) => s.list.length || s.k);
    box.replaceChildren(...sections.map(({ k, list }) => h('section', { class: 'stack' },
      h('h2', {}, k ? CORPS[k] : 'Corps à définir'),
      k === null ? h('p', { class: 'muted' }, 'Anciens comptes « forces de l\'ordre » : attribuez-leur un corps et un grade avec « Modifier ».') : null,
      list.length ? membersTable(list, (p) => [
        btn('Modifier', { sm: true, kind: 'secondary', ic: 'edit', onClick: () => changeModal(p) }),
        btn('Mot de passe', { sm: true, kind: 'secondary', ic: 'key', onClick: () => resetModal(p) }),
        btn('Retirer', { sm: true, kind: 'danger', onClick: () => remove(p) })])
        : empty('Aucun membre', 'Créez le chef de ce corps avec « Créer un chef ».'))));
  }
  await load().catch((e) => box.replaceChildren(empty('Impossible de charger les forces de l\'ordre', e.message)));
  const timer = setInterval(() => load().catch(() => {}), 30000);
  return { el, destroy: () => clearInterval(timer) };
}
