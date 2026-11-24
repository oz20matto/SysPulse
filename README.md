# SysPulse

Monitor di sistema per la **barra dei menu** di macOS, fatto in casa al posto di
Stats / iStat Menus. Ogni modulo ha la sua icona in barra; un click apre il pannello
con grafico storico e dettagli, il tasto destro (o l'ingranaggio) apre le impostazioni.

| Modulo   | In barra                 | Nel pannello |
|----------|--------------------------|--------------|
| CPU      | % + barrette storiche    | core E/P uno per uno, utente/sistema, carico medio, temperatura, uptime, processi più pesanti |
| GPU      | % + barrette             | utilizzo, renderer, tiler, temperatura |
| RAM      | % + barrette             | usata, app, wired, compressa, cache, swap, pressione, processi per memoria |
| Disco    | % usato di ogni volume (SSD, ARCH, …) | lettura/scrittura live, temperatura SSD, tutti i volumi |
| Rete     | ↑ / ↓ velocità           | download/upload, traffico dalla apertura, interfaccia, IP locale, VPN |
| Sensori  | temperatura CPU          | CPU media/picco, GPU, SSD, ventola (rpm, min–max), potenza del sistema |
| Batterie | % più bassa              | tutte le periferiche Bluetooth come nel widget Batterie (Apple, Logitech, NuPhy…) e batteria interna/UPS; si nasconde se non ce ne sono |

Niente rete, niente telemetria, niente helper privilegiato: tutto viene letto in
sola lettura da mach, sysctl, IOKit (SMC, IORegistry, HID) e SystemConfiguration.

## Build

Servono solo i **Command Line Tools** (`xcode-select --install`), non Xcode.

```sh
./build.sh --install   # prima volta: compila, copia in /Applications e avvia
./build.sh             # le volte dopo: aggiorna /Applications in-place e riavvia
```

L'icona dell'app la genera `make-icon.sh` (disegnata in codice da `make-icon.m`).
La firma usa il certificato locale di BrightSync se c'è, altrimenti ad-hoc: SysPulse
non chiede permessi (Accessibilità, Registrazione schermo…), quindi va bene in entrambi i casi.

## Impostazioni (tasto destro su un'icona)

- **Mostra in barra**, per ogni modulo: *Sempre*, *Solo sopra X* oppure *Nascosto*.
  Soglie pronte: CPU/GPU/RAM 25–90%, disco 70–95% (conta il volume più pieno), rete 1–100 MB/s, temperatura
  60–90 °C; per le batterie è al contrario (*solo sotto* 50–10%). Dopo l'ultimo
  superamento l'icona resta in barra 10 s, così non sfarfalla sul confine.
  Se in quel momento non c'è nessuna icona visibile, compare una piccola icona
  SysPulse, così le impostazioni restano raggiungibili.
- **Aggiorna ogni** 1 / 2 / 5 s. Le temperature si leggono ogni ~2 s; volumi,
  interfaccia di rete e batterie ogni ~10 s.
- **Avvia all'accesso**: attivato da solo al primo avvio da /Applications.
- Le icone si riordinano con ⌘-trascina, e la posizione resta.

## Note

- Su Apple Silicon la temperatura CPU è la media delle chiavi SMC `Tp*`/`Te*`
  (core performance/efficiency), la GPU è la media di `Tg*`, l'SSD è il sensore HID "NAND".
- Con una VPN o un proxy in modalità TUN (interfaccia `utun…`) la rete misura la
  scheda fisica (`en…`), che porta tutto il traffico reale. Il tunnel viene indicato nel pannello.
- I processi di root non sono leggibili senza privilegi: la lista dei processi
  mostra quelli dell'utente, cioè le app.
- Consumo: ~0,5% CPU e ~60 MB di RAM con aggiornamento a 1 s.

---

Fatto da [Ozon LLP](https://ozonllp.com) · licenza MIT
