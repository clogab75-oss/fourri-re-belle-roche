/* Éditeur de la page publique d'un partenaire (/partenariat/page/:id) :
   nom affiché, slogan, présentation, logo, image de couverture, contact, publication. */
import { h, icon, loading, empty, toast, busy, btn, field } from './ui.js';
import * as api from './api.js';
import { compress } from './photos.js';

/* Champ image : aperçu, choix d'un fichier (compressé avant envoi), retrait. */
function imageField({ id, label, hint, current, max, round }) {
  let blob = null; let removed = false; let previewUrl = api.partnerImageUrl(current);
  const prev = h('div', { class: `pimg-prev${round ? ' round' : ''}` });
  const input = h('input', { type: 'file', id, accept: 'image/jpeg,image/png,image/webp', class: 'sr-only' });
  const draw = () => { prev.style.backgroundImage = previewUrl ? `url("${previewUrl}")` : ''; prev.textContent = previewUrl ? '' : 'Aucune image'; clearBtn.hidden = !previewUrl; };
  const clearBtn = btn('Retirer', { sm: true, kind: 'ghost', onClick: () => { blob = null; removed = true; if (previewUrl && previewUrl.startsWith('blob:')) URL.revokeObjectURL(previewUrl); previewUrl = null; input.value = ''; draw(); } });
  input.addEventListener('change', async () => {
    const f = input.files && input.files[0]; if (!f) return;
    try { blob = await compress(f, max); removed = false; if (previewUrl && previewUrl.startsWith('blob:')) URL.revokeObjectURL(previewUrl); previewUrl = URL.createObjectURL(blob); draw(); }
    catch (e) { toast(e.message, 'error'); input.value = ''; }
  });
  draw();
  return {
    el: h('div', { class: 'field' }, h('label', { for: id }, label), prev,
      h('div', { class: 'row', style: { gap: '8px', marginTop: '8px' } }, btn('Choisir une image', { sm: true, kind: 'secondary', ic: 'camera', onClick: () => input.click() }), clearBtn, input),
      hint ? h('span', { class: 'hint' }, hint) : null),
    /* Envoie l'image si elle a changé et renvoie le chemin à enregistrer */
    async resolve(partnershipId, uploaded) {
      if (blob) { const path = await api.uploadPartnerImage(partnershipId, blob); uploaded.push(path); return path; }
      return removed ? null : current;
    },
    changed: () => !!blob || removed,
    old: () => current,
  };
}

export default async function partnerPageEditor(ctx) {
  const pid = ctx.params && ctx.params.id;
  const box = h('div', {}, loading());
  const el = h('div', { class: 'container page', style: { maxWidth: '860px' } }, box);

  let p; let page;
  try {
    const mine = await api.myPartnerships();
    p = mine.find((x) => x.id === pid);
    page = p ? (await api.partnerPages()).find((x) => x.partnership_id === pid) : null;
  } catch (e) { box.replaceChildren(empty('Impossible de charger votre page', e.message)); return { el }; }
  if (!p || p.status !== 'acceptee') {
    box.replaceChildren(h('div', { class: 'stack' }, empty('Page indisponible', 'Seuls les partenariats actifs ont une page publique.'), h('a', { class: 'btn secondary', href: '#/partenariat' }, 'Retour à mon partenariat')));
    return { el };
  }
  page = page || { display_name: p.company_name, published: false, hidden_by_admin: false };

  const name = h('input', { class: 'input', id: 'pp-name', maxlength: '80', value: page.display_name || p.company_name, autocomplete: 'off' });
  const tagline = h('input', { class: 'input', id: 'pp-tag', maxlength: '120', value: page.tagline || '', placeholder: 'Une phrase qui vous résume', autocomplete: 'off' });
  const desc = h('textarea', { class: 'input', id: 'pp-desc', rows: '8', maxlength: '3000', placeholder: 'Présentez votre entreprise : ce que vous proposez, votre histoire, vos avantages pour les clients de la fourrière…' }, page.description || '');
  const address = h('input', { class: 'input', id: 'pp-addr', maxlength: '120', value: page.address || '', placeholder: 'Ex. 12 rue du Port, Belle Roche', autocomplete: 'off' });
  const hours = h('input', { class: 'input', id: 'pp-hours', maxlength: '120', value: page.hours || '', placeholder: 'Ex. 7h – 19h, tous les jours', autocomplete: 'off' });
  const phone = h('input', { class: 'input', id: 'pp-phone', maxlength: '40', value: page.phone || '', placeholder: 'Téléphone RP', autocomplete: 'off' });
  const discord = h('input', { class: 'input', id: 'pp-discord', maxlength: '200', value: page.discord_url || '', placeholder: 'https://discord.gg/…', autocomplete: 'off', inputmode: 'url' });
  const logo = imageField({ id: 'pp-logo', label: 'Logo', hint: 'Carré de préférence. JPEG, PNG ou WebP.', current: page.logo_path, max: 600, round: true });
  const cover = imageField({ id: 'pp-cover', label: 'Image de couverture', hint: 'Bandeau large affiché en haut de votre page.', current: page.cover_path, max: 1600 });
  const pub = h('input', { id: 'pp-pub', type: 'checkbox', checked: !!page.published });

  const saveBtn = h('button', { class: 'btn', type: 'button' }, 'Enregistrer');
  async function save() {
    const uploaded = [];
    try {
      const logoPath = await logo.resolve(pid, uploaded);
      const coverPath = await cover.resolve(pid, uploaded);
      await api.savePartnerPage(pid, { displayName: name.value.trim(), tagline: tagline.value.trim(), description: desc.value.trim(), address: address.value.trim(),
        phone: phone.value.trim(), hours: hours.value.trim(), discord: discord.value.trim(), logo: logoPath, cover: coverPath, published: pub.checked });
      // Les anciennes images remplacées ou retirées sont supprimées une fois la page enregistrée.
      await api.removePartnerImages([logo.changed() ? logo.old() : null, cover.changed() ? cover.old() : null]);
      toast(pub.checked ? 'Page enregistrée et publiée.' : 'Page enregistrée (non publiée).', 'ok');
      location.hash = '#/partenariat';
    } catch (e) { await api.removePartnerImages(uploaded); throw e; }
  }
  saveBtn.addEventListener('click', () => busy(saveBtn, save));

  box.replaceChildren(h('div', { class: 'stack-lg' },
    h('div', { class: 'page-head' }, h('div', {}, h('h1', { style: { fontSize: 'clamp(1.6rem,3.5vw,2.2rem)' } }, 'Ma page publique'),
      h('p', {}, `Personnalisez la page de « ${p.company_name} » visible par tous les visiteurs.`)),
      h('a', { class: 'btn secondary', href: '#/partenariat' }, icon('left'), 'Retour')),
    page.hidden_by_admin ? h('div', { class: 'banner' }, icon('alert'), h('div', {}, 'L\'administrateur a masqué votre page. Vous pouvez la modifier, mais elle ne sera pas visible tant qu\'il ne l\'a pas ré-affichée.')) : null,
    h('section', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Présentation'),
      h('div', { class: 'form-grid' }, field('Nom affiché', name), field('Slogan', tagline), h('div', { class: 'full' }, field('Description', desc, '3000 caractères maximum.')))),
    h('section', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Images'), h('div', { class: 'form-grid' }, logo.el, cover.el)),
    h('section', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Contact et infos pratiques'),
      h('div', { class: 'form-grid' }, field('Adresse', address), field('Horaires', hours), field('Téléphone', phone), field('Lien (Discord, site…)', discord, 'Doit commencer par https://'))),
    h('section', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Publication'),
      h('label', { class: 'check' }, pub, h('span', {}, h('strong', {}, 'Publier ma page'), h('span', { class: 'muted' }, ' — elle apparaît alors sur la page « Partenaires » ouverte à tous.'))),
      h('div', { class: 'row', style: { gap: '8px' } }, saveBtn,
        page.published && !page.hidden_by_admin ? h('a', { class: 'btn secondary', href: '#/partenaires/' + pid }, icon('external'), 'Voir ma page publique') : null))));
  return { el };
}
