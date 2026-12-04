/* Page publique des partenaires : liste (/partenaires) et fiche d'un partenaire (/partenaires/:id).
   Visible sans compte. Chaque partenaire gère lui-même le contenu de sa fiche. */
import { h, icon, loading, empty } from './ui.js';
import * as api from './api.js';
import { dateOnly } from './format.js';

const initial = (name) => (name || '?').trim().charAt(0).toUpperCase();
const safeLink = (u) => (/^https:\/\/[^\s<>"]+$/.test(u || '') ? u : null);

function logoEl(p, cls = '') {
  const url = api.partnerImageUrl(p.logo_path);
  return url ? h('img', { class: `plogo ${cls}`, src: url, alt: `Logo de ${p.display_name}`, loading: 'lazy' })
    : h('span', { class: `plogo ph ${cls}`, 'aria-hidden': 'true' }, initial(p.display_name));
}

function card(p) {
  const cover = api.partnerImageUrl(p.cover_path);
  return h('a', { class: 'pcard', href: '#/partenaires/' + p.partnership_id },
    h('div', { class: 'pcover', style: cover ? { backgroundImage: `url("${cover}")` } : {} }),
    h('div', { class: 'pbody' },
      logoEl(p, 'sm'),
      h('div', { class: 'grow' },
        h('h3', {}, p.display_name),
        p.activity ? h('span', { class: 'badge plain' }, p.activity) : null,
        p.tagline ? h('p', { class: 'muted' }, p.tagline) : null)));
}

function detail(p) {
  const cover = api.partnerImageUrl(p.cover_path);
  const link = safeLink(p.discord_url);
  const rows = [
    p.address ? ['Adresse', p.address] : null,
    p.hours ? ['Horaires', p.hours] : null,
    p.phone ? ['Téléphone', p.phone] : null,
  ].filter(Boolean);
  return h('article', { class: 'stack-lg' },
    h('a', { class: 'btn secondary sm', href: '#/partenaires', style: { alignSelf: 'flex-start' } }, icon('left'), 'Tous les partenaires'),
    h('div', { class: 'phero card' },
      h('div', { class: 'pcover big', style: cover ? { backgroundImage: `url("${cover}")` } : {} }),
      h('div', { class: 'phead' }, logoEl(p, 'lg'),
        h('div', { class: 'grow' }, h('h1', { style: { fontSize: 'clamp(1.6rem,3.5vw,2.2rem)' } }, p.display_name),
          p.tagline ? h('p', { class: 'muted' }, p.tagline) : null,
          h('div', { class: 'row', style: { gap: '8px', marginTop: '6px' } }, p.activity ? h('span', { class: 'badge' }, p.activity) : null,
            p.since ? h('span', { class: 'muted small' }, `Partenaire depuis le ${dateOnly(p.since)}`) : null)))),
    h('div', { class: 'pgrid2' },
      h('section', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Présentation'),
        h('p', { style: { whiteSpace: 'pre-wrap' } }, p.description || 'Aucune description pour le moment.')),
      rows.length || link ? h('aside', { class: 'card card-pad stack' }, h('h2', { class: 'card-title' }, 'Infos pratiques'),
        ...rows.map(([k, v]) => h('div', {}, h('div', { class: 'muted small' }, k), h('div', {}, v))),
        link ? h('a', { class: 'btn', href: link, target: '_blank', rel: 'noopener noreferrer' }, icon('external'), 'Nous retrouver en ligne') : null) : null));
}

export default async function partnersPublicPage(ctx) {
  const id = ctx.params && ctx.params.id;
  const box = h('div', {}, loading());
  const el = h('div', { class: 'container page' }, box);
  try {
    if (id) {
      const p = await api.publicPartner(id);
      box.replaceChildren(p ? detail(p) : h('div', { class: 'stack' }, empty('Page introuvable', "Ce partenaire n'existe pas ou sa page n'est pas publique."),
        h('a', { class: 'btn secondary', href: '#/partenaires' }, 'Voir tous les partenaires')));
    } else {
      const list = await api.publicPartners();
      box.replaceChildren(h('div', { class: 'stack-lg' },
        h('div', { class: 'page-head' }, h('div', {}, h('h1', { style: { fontSize: 'clamp(1.8rem,4vw,2.4rem)' } }, 'Nos partenaires'),
          h('p', {}, 'Les entreprises qui travaillent avec la fourrière de Belle Roche.')),
          h('a', { class: 'btn', href: '#/partenariat' }, icon('briefcase'), 'Devenir partenaire')),
        list.length ? h('div', { class: 'pgrid' }, list.map(card)) : empty('Aucun partenaire pour le moment', 'Les pages des entreprises partenaires apparaîtront ici.')));
    }
  } catch (e) { box.replaceChildren(empty('Impossible de charger les partenaires', e.message)); }
  return { el };
}
