// Run after npm run build. Checks the actual generated HTML, not source templates.
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import test from 'node:test';
const root = new URL('../dist/', import.meta.url);
const origin = 'https://fullposcloud.fulltechrd.com';
const pages = ['/', '/precios', '/funciones', '/descargas', '/soporte', '/terminos', '/privacidad', '/punto-de-venta-republica-dominicana', '/facturacion-electronica', '/software-de-facturacion'];
const html = path => readFileSync(new URL(path === '/' ? 'index.html' : `${path.slice(1)}/index.html`, root), 'utf8');
const sitemap = readFileSync(new URL('sitemap.xml', root), 'utf8');
for (const path of pages) {
  test(`SEO generated page ${path}`, () => {
    const body = html(path);
    assert.ok(body.includes(`rel="canonical" href="${origin}${path}"`));
    assert.equal((body.match(/<h1(?:\s|>)/g) || []).length, 1);
    assert.ok(!body.includes('content="noindex'));
    assert.ok(sitemap.includes(`<loc>${origin}${path}</loc>`));
    assert.match(body, /property="og:image" content="https:\/\/fullposcloud.fulltechrd.com\/img\/devices.webp"/);
    const blocks = [...body.matchAll(/<script type="application\/ld\+json">(.*?)<\/script>/gs)].map(match => JSON.parse(match[1]));
    assert.ok(blocks.some(block => block['@type'] === 'WebPage' && block.url === origin + path));
    assert.ok(blocks.some(block => block['@type'] === 'Organization' && block.logo.endsWith('/img/logo-512.webp')));
    assert.ok(blocks.every(block => !block.aggregateRating), 'No invented review scores');
  });
}
test('software offers use the published plan catalogue and no invented ratings', () => {
  const software = [...html('/').matchAll(/<script type="application\/ld\+json">(.*?)<\/script>/gs)].map(match => JSON.parse(match[1])).find(block => block['@type'] === 'SoftwareApplication');
  assert.deepEqual(software.offers.map(offer => offer.price), [1000, 2500, 3500, 5000]);
  assert.ok(software.offers.every(offer => offer.priceCurrency === 'DOP'));
});
test('internal pages stay out of sitemap and explicitly request noindex', () => {
  for (const path of ['/login', '/registro', '/recuperar', '/preparando', '/bienvenida', '/404']) {
    const body = path === '/404' ? readFileSync(new URL('404.html', root), 'utf8') : html(path);
    assert.ok(body.includes('noindex'), path);
    assert.ok(!sitemap.includes(`<loc>${origin}${path}</loc>`));
  }
});
test('new pages are linked from the existing site and to registration and plans', () => {
  for (const path of pages.slice(-3)) {
    assert.ok(html('/').includes(`href="${path}"`));
    assert.ok(html(path).includes('href="/registro"'));
    assert.ok(html(path).includes('href="/precios"'));
  }
});
