# TestDeck – Linee guida di sviluppo

## 1. Convenzioni (allineate a LaraDeck)
- **Stato**: un `@MainActor @Observable final class AppState`, iniettato con `.environment(appState)`. Le view lo leggono con `@Environment(AppState.self)` e usano `@Bindable` per i binding. Niente `ObservableObject`.
- **Servizi con stato**: classi `*Manager` / `*Service` possedute da `AppState`, che le crea nel suo `init` (DI manuale, come LaraDeck).
- **Logica pura**: `enum` con funzioni statiche (`ProjectScanner`, `JUnitParser`, …) oppure `struct` `Sendable`. Sta in `TestDeckKit` o `DeckKit`, mai nel target app.
- **View**: `*View`, `*Sheet`, `*Row`, `*Badge`, `*Banner`. Le sottoviste piccole sono `private struct` nello stesso file. Una cartella per feature in `TestDeck/UI/<Feature>/`.
- **Nomi**: inglese nel codice.
- **Lingue**: l'utente sceglie inglese o italiano in Impostazioni › Generale (`DeckLocalization` di DeckKit, non la lingua di macOS). Ogni testo visibile passa da `tr("English text")`, con `{1}`, `{2}`… per i valori (`tr("Run {1}", name)`); i plurali da `trCount(n, one:, other:)`. La chiave è il testo inglese, la traduzione sta in `TestDeck/App/Localization/ItalianStrings.swift` (vale anche per i messaggi di `TestDeckKit`). `scripts/check-translations.py` elenca le traduzioni mancanti o non più usate; `scripts/localize.py` converte le stringhe di un file nuovo (rivedere il diff). Date e durate usano `.locale(Localization.locale)`. Non si traducono: comandi, percorsi, chiavi, marker cercati nell'output, nomi di prodotto, i report esportati.

## 2. Swift e concorrenza
- Swift 6, strict concurrency completa. Niente `@unchecked Sendable` senza un commento che spieghi perché è sicuro.
- Lavoro pesante (scan, parsing, query) fuori dal main actor: `actor`, `Task.detached` o funzioni `nonisolated async`.
- Processi solo tramite `DeckProcess.ProcessRunner`. Vietato `Process` diretto nelle feature.
- Argomenti sempre come array. Mai `sh -c "<stringa interpolata>"` con input dell'utente o del progetto. Se una shell serve davvero (es. `preCommands` definiti dall'utente), la si esegue in modo esplicito, mostrando il comando.

## 3. Test
- **Swift Testing** (`@Suite`, `@Test`, `#expect`) in `DeckKit` e `TestDeckKit`.
- Fixture in `Tests/…/Fixtures/`:
  - progetti campione (laravel-phpunit, laravel-pest, php-plain, without-tests, dangerous-db)
  - output reale dei framework per versione (`phpunit/11.5/teamcity-failures.txt`, `pest/3.x/junit-datasets.xml`, …)
- Le fixture di output si generano su progetti veri e si salvano così come sono, mai scritte a mano.
- Il database si testa su `DatabaseQueue()` in memoria. I processi si testano con script temporanei (`/bin/sh` con `sleep`, `exit N`, figli in background).
- Comandi:
  - `swift test --package-path ~/Works/DeckKit`
  - `swift test --package-path Packages/TestDeckKit`
  - `xcodebuild -project TestDeck.xcodeproj -scheme TestDeck -derivedDataPath .build/DerivedData build test`
  - senza account di sviluppo configurato: aggiungere `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=`

## 4. Definizione di "fatto" per uno step
1. Compila senza warning nuovi.
2. Test automatici verdi per la logica introdotta.
3. Verifica manuale descritta nello step del ROADMAP.md, eseguita.
4. **Nessun mockup, dato finto o pulsante senza funzione.** Se una funzione non c'è, la sua voce o il suo pulsante non compare.
5. Documentazione aggiornata quando cambia una scelta (questi file .md).

## 5. Regole di sicurezza
- **Import e discovery = sola lettura.** Nessun `composer`, `php`, `npm` o `artisan` viene eseguito finché l'utente non preme un pulsante che mostra il comando.
- **Modifiche al progetto** (wizard, generatori, git hook) passano sempre da diff, poi conferma, poi scrittura. Con backup del file originale.
- **Segreti**: i valori di `.env*` con chiave che contiene `PASSWORD`, `SECRET`, `KEY`, `TOKEN`, `PRIVATE`, `DSN` vanno mascherati in UI, log, export e storico. Le run configuration esportate non contengono env con segreti.
- **DatabaseGuard** (prima di ogni run Laravel; implementato allo step 8 e completato allo step 13):
  1. Calcola la connessione effettiva: `phpunit.xml <env>` / `<server>` (con `force`), poi `.env.testing`, poi `.env`, con le variabili del profilo che hanno la precedenza.
  2. **Blocca con conferma** se DB_DATABASE/DB_HOST di test coincidono con quelli di `.env`, se il driver non è sqlite e il nome del DB non contiene `test`, se l'host non è locale o di un container noto, oppure se `APP_ENV` effettivo è `production`.
  3. Considera più rischiosi i test che usano `RefreshDatabase`, `DatabaseMigrations` o `DatabaseTruncation`.
  4. Non si fida di `APP_ENV` da solo e non considera Docker un isolamento garantito.
  5. La conferma vale per la combinazione (progetto, profilo, hash della configurazione DB) e decade se questa cambia.
- **Regole implementate** (`TestDeckKit/Safety`):
  - **Pericolo**, con conferma obbligatoria:
    - DB di test uguale a quello di `.env` (connessione, nome e host);
    - `APP_ENV` `production` o `prod`;
    - nome del DB che contiene la parola `prod`, `production` o `live`;
    - host esterno in presenza di trait distruttivi.
  - **Avviso**, che non blocca un run manuale (scritto in console) ma blocca i run automatici futuri (`blocksAutomaticRuns`):
    - nome del DB ereditato da `.env`;
    - host su rete privata;
    - host esterno senza trait distruttivi;
    - `APP_ENV` diverso da `testing` con trait distruttivi.
  - **Trait distruttivi** (`RefreshDatabase`, `LazilyRefreshDatabase`, `DatabaseMigrations`, `DatabaseTruncation`): letti dal lexer PHP, quindi commenti e stringhe sono ignorati. Contano solo per i file dei test che stanno per girare, più quelli dichiarati per tutti in `tests/Pest.php` o nelle classi base `*TestCase`.
  - **Host**: `localhost`/`127.*` → locale; servizio del compose del progetto → container; `10.*`, `192.168.*`, `172.16–31.*` → rete privata; nomi con punti o IP pubblici → esterno.
  - **Conferma**: un pannello mostra i valori effettivi con la loro fonte, i motivi, i trait e i file. Serve una casella di accettazione esplicita, e l'accettazione vale solo per quella combinazione esatta di valori, profilo e trait.
- Percorsi: i path passati ai processi vengono normalizzati e devono stare dentro la root del progetto (salvo binari risolti da `RuntimeResolver`).

## 6. Git
- Branch per step: `step/NN-descrizione`. Commit piccoli.
- LaraDeck e AgentDeck **non si modificano**. Se un fix serve anche lì, va annotato in `ROADMAP.md` → "Proposte per le app sorelle".
