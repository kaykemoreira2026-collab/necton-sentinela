// Service worker mínimo: necessário para o Chrome oferecer "Instalar app".
// Não guarda nada em cache (os dados sempre vêm do servidor, sempre atualizados).
self.addEventListener('install', () => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', e => { e.respondWith(fetch(e.request)); });
