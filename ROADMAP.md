# TestDeck – Roadmap

Sviluppo a piccoli step. Ogni step compila, ha i suoi test e si verifica a mano prima di passare al successivo (vedi DEVELOPMENT_GUIDELINES.md §4).

**Fuori scope per ora**: MCP server, funzioni AI, coding agent, integrazioni CI/CD.

## Fase 0 – Analisi e documentazione
- [x] **Step 0** – Analisi di LaraDeck e AgentDeck; ARCHITECTURE, DESIGN_SYSTEM, FRAMEWORK_DRIVERS, DATA_MODEL, DEVELOPMENT_GUIDELINES, ROADMAP.

## Fase 1 – MVP

| Step | Contenuto | Verifica |
|---|---|---|
| [x] 1 | **DeckKit/DeckDesign**: porting del tema LaraDeck, token, componenti, colori degli stati test | `swift build`, preview light/dark |
| [x] 2 | **DeckKit/DeckProcess + DeckGit**: `ProcessRunner` (AsyncStream, process group, cancel, timeout), `RuntimeResolver`, `GitService` | test con script e repo temporanei |
| [x] 3 | **Scheletro app**: xcodeproj, TestDeckKit, AppState, NavigationSplitView, Settings › Appearance | l'app si avvia e i temi funzionano |
| [x] 4 | **GRDB + progetti**: AppDatabase, migrazioni, aggiunta (panel e drag and drop), preferiti, gruppi, ricerca, Finder/Terminale/IDE, branch git | test DB; i progetti persistono |
| [x] 5 | **Project Discovery** (sola lettura) + pagina Overview con i problemi | fixture + 2-3 progetti reali |
| [x] 6 | **Driver PHPUnit/Pest** + **Test Explorer** statico | fixture PHPUnit 10/11, Pest 2/3 |
| [x] 7 | **Execution Profile**: locale, Herd, Valet, Compose, Sail + Validate | test del command builder |
| [x] 8 | **ExecutionEngine** + Console, Run e Stop | stop che uccide tutto il gruppo di processi |
| [x] 9 | **TeamCity + JUnit parser**, stati live nell'albero | fixture di output reali |
| [x] 10 | **Inspector**: errore, stack trace, diff, apertura nell'IDE alla riga | test fallito → riga giusta |
| [x] 11 | **Storico** + **Run Failed** persistente + regressioni rispetto al run precedente | Run Failed esegue solo i falliti |
| [x] 12 | **Run Configurations**: più passi (tutto, suite, cartella o file, gruppo, test), stop al primo fallimento, profilo, argomenti extra, duplica, export/import JSON | round-trip |
| [x] 13 | **DatabaseGuard** completo: trait distruttivi per ambito, host (locale, container, rete, esterno), nomi da produzione, APP_ENV, pannello di conferma, verifica nel Validate | fixture sicure e pericolose + 3 progetti reali |
| [x] 14 | **Coverage**: Clover/Cobertura su stderr, Xdebug/PCOV, locale e container, soglia, andamento, regressioni per file, sorgente colorato | fixture + progetto reale |
| [x] 15 | **Dashboard** nell'Overview: 8 KPI (ultimo run completo separato dai parziali), 7 grafici Swift Charts, test più lenti e più instabili | coerente con lo storico |
| [x] 16 | **Configuration Wizard**: framework (Pest/PHPUnit via Composer), autoload di tests/, DB di test in phpunit.xml (SQLite in memoria o dedicato), `<source>` per la coverage, driver di coverage (istruzioni), test diagnostico. Diff, comandi, conferma, backup | progetto senza test → primo test verde |

Chiusura MVP: verifica dei 17 criteri di accettazione della specifica (§33).

### Criteri di accettazione MVP (§33)
| # | Criterio | Dove |
|---|---|---|
| 1 | Importare un progetto Laravel | Sidebar: Add Project, ⌘O, drag and drop |
| 2 | Riconoscere PHPUnit/Pest | Discovery (Overview), driver |
| 3 | Identificare i test | Test Explorer (discovery statica, symlink inclusi) |
| 4 | Ambiente locale o Docker | Environments: Local, Herd, Valet, Compose, Sail, container |
| 5 | Eseguire un singolo test | Run dal menu contestuale e dall'Inspector |
| 6 | Eseguire una suite | Run sulla suite, Run All, configurazioni |
| 7 | Risultati durante e dopo | TeamCity in diretta, poi JUnit; albero, barra di esecuzione, console |
| 8 | Errori e stack trace | Inspector: messaggio, diff, stack cliccabile |
| 9 | Aprire il codice nell'IDE | Doppio clic, Inspector, stack, coverage (alla riga) |
| 10 | Rieseguire solo i falliti | Run Failed (⇧⌘R), anche dopo un riavvio |
| 11 | Storico | History: filtri, dettaglio, regressioni, Run Again |
| 12 | Report di coverage | Coverage: totali, soglia, andamento, file, sorgente |
| 13 | Configurazione salvata | Configurations: passi, export/import |
| 14 | Problemi di configurazione | Overview › Problems, Validate, controllo DB |
| 15 | Wizard | Configuration Wizard |
| 16 | Interrompere un run | Stop: gruppo di processi in locale, processo nel container in Docker |
| 17 | Più progetti | Sidebar, gruppi, una sessione per progetto, run in parallelo tra progetti |

### Rimandati dall'MVP
- ~~Aggiornamento automatico dell'albero dei test via FSEvents~~: fatto nello step 17.
- ~~Notifiche macOS a fine run~~: fatto nello step 17.
- Esecuzione parallela (`--parallel`, paratest): `maxParallel` è nel modello.
- Ambienti SSH e profili per strumenti Node (Fase 2/3).
- Test preferiti e selezione multipla per l'esecuzione (con step 8 e 11).
- Import/export della configurazione progetti e rilevamento delle modifiche ai file di configurazione (FSEvents), da fare insieme al Watch Mode.
- Colore personalizzato del progetto: il campo `colorHex` esiste, manca il selettore.

## Fase 2 – Advanced Testing
Stesse regole dell'MVP: ogni step compila, ha i suoi test, si prova a mano e si chiude solo con la revisione.

- [x] **Step 17 – Watch Mode.** FSEvents su `app/`, `src/`, `tests/`, `config/`, `routes/`, `database/` e sui pacchetti in `vendor/` collegati con symlink. Debounce, ignore (`vendor/` reale, `storage/`, `node_modules/`, `.git/`). Strategie: test del file modificato, test correlati (`Foo.php` → `FooTest.php`), suite intera, configurazione scelta. Non parte se c'è già un run, si accoda al massimo uno. Albero aggiornato in automatico, notifica macOS a fine run (solo se l'app non è in primo piano o fallisce qualcosa).
- [x] **Step 18 – Code Quality: Pint.** Driver per strumenti che non sono test: rilevamento, comando su profilo (anche in container), `--test --format=json`, pagina **Quality** con i file da sistemare e il diff proposto. "Fix" solo su conferma, con anteprima.
- [x] **Step 19 – Code Quality: PHPStan/Larastan.** `--error-format=json`, livello e baseline da `phpstan.neon`, errori per file con salto all'editor, confronto con il run precedente (nuovi / risolti).
- [x] **Step 20 – Quality Gates.** Regole per progetto: nessun test fallito, coverage minima e non in calo, zero errori PHPStan nuovi, Pint pulito, durata massima. Esito verde/rosso nella Dashboard e nello storico.
- [x] **Step 21 – Pipeline.** Run configuration con step di tipo diverso (test, Pint, PHPStan, comando npm) e gate finale: "Pre-commit check" in un clic.
- [x] **Step 22 – Vitest e Jest.** Discovery statica di `describe`/`it`/`test` (anche `.each`, `.todo`, `.skip`, `fit`, modificatori concatenati) con i pattern di `vitest.config` / `jest.config` / `package.json`. Suite "JS · Vitest/Jest" nel Test Explorer, esecuzione locale da node_modules (file interi), avanzamento per file, risultati dal report JSON (file che non si caricano → test falliti con la causa), Run Failed, inspector con stack e riga. Coverage Clover (v8/Istanbul) nella pagina Coverage con selettore PHP / JavaScript. Regola del gate "No failing JS tests", passo "JavaScript tests" nelle pipeline e nel Pre-commit check. Storico dei run con gli E2E (`e2e_run.framework` = vitest/jest). Rinviato: profili Node in container, filtro per singolo test (`-t`), Watch Mode JS.
- [x] **Step 23a – Cypress: scoperta (sola lettura).** Tab **E2E** (solo se c'è Cypress): `cypress.config` letto senza eseguirlo (specPattern, baseUrl, supportFile, cartelle, retries, video; i valori calcolati nel codice sono segnalati), glob minimatch anche dentro `vendor/` linkati, parser statico di `describe`/`context`/`it`/`specify` con `.only`/`.skip`/`xit`, controllo che l'app al baseUrl risponda, avviso sulle spec che azzerano il database (migrateSeedDatabase, cy.php, migrate:fresh…). Doppio clic apre la spec alla riga del test.
- [x] **Step 23b – Cypress: esecuzione.** `cypress run` headless sul Mac nella coda del progetto (tutto, una spec, le spec fallite; il test singolo non esiste senza @cypress/grep), reporter JUnit per spec letto durante il run, avanzamento per spec, stato nell'albero, Inspector con errore, stack e screenshot (copiati nella cartella del run), Stop. Storico in `e2e_run` (separato dalla dashboard PHPUnit). Guardia DB: `.env.cypress` con database diverso e scambio attivo nel support file, altrimenti conferma esplicita; dopo uno Stop il `.env` di sviluppo viene ripristinato (solo rinomina). **Open Cypress** (⇧⌘O) apre `cypress open`.
- [x] **Step 23b+ – Lista test unificata.** La tab E2E non esiste più: le spec Cypress sono una suite "E2E · Cypress" nella Test Explorer, con le stesse righe, filtri, stati e Inspector dei test PHP. Run / Run Selection / Run Failed smistano tra PHPUnit/Pest e Cypress; ⌘R lancia i test PHP, il menu **E2E** lancia le spec o tutto (PHP, poi E2E); Stop ferma entrambi; la console mostra l'output dell'ultimo run. Riga compatta sopra la lista: app al baseUrl, database delle spec, Open Cypress (⇧⌘O). Coverage e Watch restano solo PHP.
- [x] **Step 23d – Cypress nel Configuration Wizard.** Per i progetti senza Cypress: script `cy:open`/`cy:run` in package.json (o un package.json nuovo), install con il package manager del progetto sul Mac (anche se il PHP gira in Docker), `cypress.config.js` (ESM o CommonJS secondo `"type"`) col baseUrl da `APP_URL`, support file, spec di esempio eseguita alla fine, cartelle di output in .gitignore, passi di laracasts/cypress come istruzioni. Cypress dichiarato ma non installato: install delle dipendenze dal wizard o dal pulsante **Install Dependencies** nella riga Cypress. Dashboard: "Tests per suite" include E2E · Cypress, con barre sottili.
- [x] **Step 23c – Playwright.** `playwright.config` letto senza eseguirlo (testDir, testMatch, testIgnore, projects, baseURL), parser di `test` / `test.describe` (skip, fixme, only, serial; `test.step` e hook esclusi; titoli `` `… ${n}` `` come template). Suite "E2E · Playwright" nella Test Explorer, `playwright test` sul Mac nella coda del progetto con un reporter di TestDeck: stato di ogni test dal vivo, test in corso e "N / M" nella barra. Ultimo tentativo per test e browser (flaky = passato con nota, `test.fail()` atteso), trace dei test falliti (`--trace=retain-on-failure`) e screenshot copiati nella cartella del run; **Open Trace** apre il trace viewer, **Open Playwright UI Mode** dal menu Runners. Storico in `e2e_run` (framework "playwright"), regola E2E del gate e totali del dashboard. Rinviato: test singolo (`--grep`), guardia database.
- [ ] **Step 24 – Dusk e Pest Browser.** Riuso di Browser Testing, prerequisiti (ChromeDriver, `APP_URL`) validati prima del run.
- [x] **Step 25 – Report.** Export di un run in Markdown, HTML, JSON, CSV, JUnit XML e PDF (A4 impaginato, stampato dall'HTML): dal dettaglio del run in History e, per l'ultimo run di PHPUnit / Pest / Vitest / Jest / Cypress / Playwright, dall'icona nella barra dei run. **Compare…** in History confronta due run (nuovi fallimenti, sistemati, ancora rossi, test aggiunti / rimossi, più lenti / più veloci, durata e coverage) ed esporta il confronto. Valori segreti nella riga di comando mascherati, CSV protetto dalle formule, XML senza caratteri di controllo. Rinviato: i run JS / E2E non sono ancora elencati nella pagina History.
- [ ] **Step 26 – Test Generator.** Scheletri di test (PHPUnit/Pest) per una classe o un controller, sempre con anteprima diff.
- [x] **Step 27 – Aggiornamenti con Sparkle.** Come AgentDeck: Sparkle 2, feed `appcast.xml` allegato all'ultima GitHub Release di `brokenicedev/testdeck` (`SUFeedURL` e `SUPublicEDKey` in `Resources/Info.plist`), controllo automatico quotidiano, "Check for Updates…" nel menu dell'app e sezione Updates in Settings. `scripts/generate-sparkle-keys.sh` (chiave nel Portachiavi, account "testdeck", backup in `secrets/`) e `scripts/release-dmg.sh` (archive, Developer ID, notarizzazione, DMG, firma Sparkle, appcast, GitHub Release). Procedura in RELEASE.md.

## Fase 3 – Developer Intelligence (da dettagliare, senza MCP/AI/CI)
Flaky detection → regressioni e confronto tra branch e commit → performance → test interessati dalle modifiche → ambienti SSH → integrazione con LaraDeck (apertura del progetto, condivisione della config PHP e Docker).

## Rimandati
MCP server · funzioni AI · integrazione AgentDeck e coding agent · CI/CD (Jenkins, GitHub Actions, GitLab, Bitbucket, Azure).

## Proposte per le app sorelle
Da valutare con autorizzazione, nessuna modifica fatta:
- Adozione di `DeckKit/DeckDesign` in LaraDeck e AgentDeck, per eliminare i duplicati di tema e componenti.
- `DeckProcess.ProcessRunner` come sostituto della parte non-PTY di `ProcessManager` in LaraDeck.
- AgentDeck: risoluzione degli eseguibili tramite il `PATH` della login shell (`RuntimeResolver`) invece di percorsi fissi.
