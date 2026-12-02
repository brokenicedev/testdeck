# TestDeck – Framework Drivers

Ogni framework è un **driver** indipendente che implementa un protocollo comune. Il resto dell'app (Explorer, Runner, History, Coverage) lavora solo sul modello normalizzato e non conosce PHPUnit, Pest o Vitest.

## 0. Rilevamento (Project Discovery, step 5)
Il rilevamento in sola lettura vive in `TestDeckKit/Discovery`:
- `FrameworkKind` è il catalogo dei 14 strumenti, con pacchetto, file di configurazione, binario e categoria.
- `ProjectScanner` produce un `DiscoveryReport` leggendo composer.json/lock, package.json/lock, phpunit.xml, `.env*`, i file compose e la CI.
- `DiscoveryRules` ne ricava i problemi, ognuno con un suggerimento e un comando da copiare.

I driver (§1) partono da `DetectedFramework` invece di rifare il rilevamento: il metodo `detect` del protocollo diventa un adattatore sul report.

Regole sul DB di test (anticipo dello step 13):
- La risoluzione segue Laravel: `phpunit.xml` `<env>`/`<server>`, poi `.env.<APP_ENV>`, poi `.env`. Se `DB_CONNECTION` non è impostato si usa il default di Laravel (sqlite da Laravel 11, mysql prima).
- **Errore** se connessione, nome e host coincidono con `.env`.
- **Avviso** se solo il nome del DB viene da `.env`. Ereditare la sola connessione è normale e non viene segnalato.

## 1. Protocollo

```swift
public protocol FrameworkDriver: Sendable {
    /// Identificatore stabile: "phpunit", "pest", "vitest", …
    static var id: FrameworkID { get }
    var displayName: String { get }
    var category: FrameworkCategory { get }          // .testing, .codeQuality
    var ecosystem: Ecosystem { get }                 // .php, .javascript, …
    var capabilities: DriverCapabilities { get }

    /// Rilevamento in sola lettura (nessuna esecuzione).
    func detect(in project: ProjectSnapshot) -> FrameworkInstallation?

    /// Scoperta statica dei test (parsing dei file sorgente).
    func discoverTests(in project: ProjectSnapshot,
                       installation: FrameworkInstallation) async throws -> [TestSuiteNode]

    /// Costruisce il comando: array di argomenti, env e cwd. Non lo esegue.
    func buildCommand(_ request: RunRequest,
                      installation: FrameworkInstallation,
                      profile: ExecutionProfile) throws -> CommandSpec

    /// Parser in streaming dell'output (eventi live). Nil se non supportato.
    func makeLiveParser() -> LiveResultParser?

    /// Risultati finali dagli artefatti prodotti (es. JUnit XML).
    func parseFinalResults(_ artifacts: RunArtifacts) throws -> [TestResultRecord]

    /// Diagnostica: problemi di configurazione noti, con suggerimenti.
    func diagnose(_ project: ProjectSnapshot,
                  installation: FrameworkInstallation) -> [DiscoveryIssue]
}

public struct DriverCapabilities: OptionSet, Sendable {
    static let staticDiscovery, runtimeDiscovery, liveEvents, junitReport,
               filterByName, runFile, runSuite, parallel, coverageClover,
               coverageCobertura, coverageLCOV, datasets, groups, stopOnFailure,
               randomOrder, rerunFailed
}
```

L'UI attiva i comandi in base alle `capabilities`: un'azione non supportata **non viene mostrata**, invece di essere mostrata disabilitata senza spiegazione.

## 2. Regole
1. **Output strutturato prima di tutto**: JUnit XML come fonte di verità finale, TeamCity o reporter ufficiali per gli eventi live. Il parsing del testo libero del terminale è solo un fallback e non è mai l'unica fonte.
2. **Detect e discovery non eseguono codice del progetto.** La scoperta runtime (es. `--list-tests-xml`) è un'azione esplicita, con il comando mostrato prima.
3. **Versioni**: ogni driver legge la versione installata (da `composer.lock` / `package-lock.json` o equivalenti) e adatta flag e parser. Le flag non supportate da una versione non vengono generate.
4. **Fixture obbligatorie**: per ogni versione supportata ci sono fixture di output reale in `Tests/Fixtures/<driver>/<versione>/` e i relativi test.
5. L'output grezzo è sempre conservato accanto ai risultati normalizzati.

## 3. PHPUnit (MVP)

| Aspetto | Implementazione |
|---|---|
| Rilevamento | `phpunit/phpunit` in `composer.lock` (`packages-dev`), `vendor/bin/phpunit`, `phpunit.xml(.dist)` |
| Versioni | 10.x, 11.x, 12.x (9.x best effort: TeamCity e JUnit esistono, ma gli attributi differiscono) |
| Suite | `<testsuites><testsuite name><directory suffix>` da `phpunit.xml` |
| Discovery statica | classi `*Test` / `extends TestCase`, metodi `test*`, attributo `#[Test]`, annotazione `@test`, `#[DataProvider]`, `#[Group]` |
| Comando | `vendor/bin/phpunit --teamcity --log-junit <tmp>/junit.xml [--filter <regex>] [--testsuite <n>] [<path>]` |
| Live | TeamCity: `##teamcity[testStarted name= locationHint=]`, `testFailed`, `testIgnored`, `testFinished duration=` |
| Finale | JUnit XML: `testsuite`/`testcase` con `file`, `line`, `class`, `assertions`, `time`; `<failure>`, `<error>`, `<skipped>` |
| Coverage | `--coverage-clover <tmp>/clover.xml` (richiede PCOV o Xdebug) |
| Rerun failed | `--filter` costruito dagli ID (`Class::method`, con escape regex) |
| Stati | risky e incomplete si ricavano da TeamCity e dal messaggio, perché JUnit li appiattisce su skipped o failure |

## 4. Pest (MVP)

| Aspetto | Implementazione |
|---|---|
| Rilevamento | `pestphp/pest` in `composer.lock`, `vendor/bin/pest`, `tests/Pest.php` |
| Versioni | 2.x (su PHPUnit 10), 3.x (su PHPUnit 11), 4.x quando disponibile |
| Discovery statica | chiamate top-level `test('…')`, `it('…')` (prefisso "it "), `describe('…', fn)` annidati, `->with(...)` / dataset, `->group()`, `->skip()`, `->todo()`; anche le classi PHPUnit nella stessa cartella |
| Comando | `vendor/bin/pest --teamcity --log-junit <tmp>/junit.xml [--filter] [--testsuite] [<path>]` |
| Live / finale | come PHPUnit (Pest usa il motore di PHPUnit); i nomi `it`/`describe` vanno normalizzati (`describe → test` con separatore ` → `) |
| Extra | `--parallel` (con paratest), `--dirty`, `--retry` (Pest 3) in base alla versione |

## 5. Identità dei test
Un test ha un **ID stabile** indipendente dai run:

```
<relativeFilePath>::<Namespace\Class>::<method>             classe PHPUnit (eseguita da PHPUnit o da Pest)
<relativeFilePath>::<describe> → … → <name>                  funzione Pest (it() ha il prefisso "it ")
… + "#<datasetKey>"                                          singolo caso di dataset (noto solo a runtime)
```
**Scelta**: l'ID **non** contiene il framework. Se un progetto passa da PHPUnit a Pest, che esegue anche le classi PHPUnit, lo storico dei test di classe resta collegato. Il framework che ha eseguito il test è salvato nel run.

Questo ID collega la discovery statica, gli eventi TeamCity (`locationHint`) e i `testcase` JUnit (`file` + `class` + `name`). Se l'abbinamento fallisce, il risultato viene comunque salvato come test "non scoperto" e non viene perso.

## 5b. Discovery statica PHP (step 6)
`PHPLexer` è un tokenizer minimo che gestisce stringhe, escape, commenti, docblock, `#[...]`, heredoc/nowdoc e `?>`. Su di esso lavora `PHPTestParser`:
- **Classi PHPUnit**: classi non astratte che finiscono in `Test` o estendono `*TestCase`/`*Test`. Sono test i metodi pubblici non statici con prefisso `test`, attributo `#[Test]` o annotazione `@test`.
  - Gruppi da `#[Group]` / `@group`.
  - Dataset da `#[DataProvider]`, `#[TestWith]`, `@dataProvider`, `@testWith`.
  - Classi anonime, `Foo::class`, metodi protected/private e codice nelle stringhe vengono ignorati.
- **Pest**: chiamate `test()`, `it()`, `arch()`, `todo()` all'inizio di un'istruzione, anche nel corpo di un `fn () =>`, con `describe()` annidati.
  - La catena `->with()` indica un dataset, `->group()` i gruppi, `->skip()` e `->todo()` lo stato.
- **File considerati**: quelli che PHPUnit caricherebbe, cioè le cartelle e i `<file>` delle suite con il loro `suffix` (default `Test.php`), esclusi gli `<exclude>`. I symlink sono seguiti (repository Composer di tipo `path` in `vendor/`).
- **Cache** (`TestDiscoveryCache`): un file viene riletto solo se cambiano data di modifica o dimensione.
- **Limiti noti**: non vengono visti i test generati dinamicamente, i metodi ereditati da classi astratte di altri file e i nomi dei singoli data set. Per questi casi è prevista la discovery runtime (`--list-tests-xml`), opzionale perché esegue codice del progetto.
- **Verifica** su un progetto reale (testpulse-laravel13): 479 test in 68 file, 101 ms la prima volta e 2 ms con la cache. Il conteggio coincide con un grep indipendente, una volta tolti i doppi conteggi.

## 5c. Esecuzione (step 8)
- Il comando passa sempre dal PHP del profilo: `php vendor/bin/pest|phpunit <ambito>`, con l'output normale del framework nella console.
- **Ambiti**: tutto; `--testsuite <nome>`; cartella o file (percorso relativo, valido sia in locale sia nel container); test (`--filter` più il file, se unico).
- **Filtro**: sempre una regex delimitata ed escapata, del tipo `/(?:A|B)(?:$|#| with data set | with \()/`.
  - Una stringa senza delimitatori **non** viene escapata da PHPUnit. `Tests\Unit\X::y` non trovava nulla: verificato con PHPUnit 11.5.
  - Il confine finale fa sì che `adds numbers` non esegua anche `adds numbers twice`, mentre lascia passare i suffissi dei dataset (PHPUnit ` with data set …`, Pest ` with (…)`). Verificato con Pest 5.3.7 su PHPUnit 13.4.
  - **Limite noto**: un test chiamato "X with data set …" è indistinguibile da un dataset di "X".
- **Coda** (`ExecutionEngine`): un run alla volta per progetto (stessa `resourceKey`), progetti diversi in parallelo.
  - **Fasi**: pre → main → post. Se un pre fallisce, i test non partono; i post girano anche quando i test falliscono, non quando il run è fermato.
  - **Esito dal codice di uscita**: 0 passed, 1 failed, ≥2 errore del runner. Poi Stop, timeout, oppure impossibilità di avviare.
- **Output grezzo**: in `Runs/<id>/stdout.log`, `stderr.log` e `command.txt`. La console mostra le ultime 3000 righe senza codici ANSI.
- **Chiusura dell'app**: `ProcessRunner.terminateAllSynchronously()` ferma ogni processo ancora attivo.
- **Container: Stop vero** (bug trovato su Sail, step 10). Uccidere il client locale `docker compose exec` **non** ferma il processo nel container, perché Docker non inoltra il segnale. Il PHPUnit orfano continuava a scrivere sul DB di test e i run successivi andavano in deadlock su Postgres.
  - Il comando nel container è `sh -c 'mkdir -p /tmp/testdeck && echo $$ > /tmp/testdeck/project<id>-<run>.pid && exec "$@"'`.
  - Stop, timeout e chiusura dell'app eseguono uno script di stop nel container: SIGTERM ai figli e al processo, poi SIGKILL. Agisce solo se `/proc/<pid>/cmdline` contiene `vendor/bin/`, per non colpire un PID riusato.
  - Prima di ogni run nel container, un passo interno ferma gli orfani di quel progetto: quelli con file PID e quelli lanciati senza, riconosciuti da `--log-teamcity php://stderr` e dalla cartella di lavoro uguale al percorso del progetto nel container. I run dello stesso progetto non si sovrappongono mai, quindi un processo di test ancora vivo è per forza orfano.
  - Verificato con un container reale `sail-8.4/app`: bug riprodotto, poi Stop, pulizia e orfano "vecchio stile" tutti risolti.
- **Sail**: `WWWUSER` e `WWWGROUP` vengono impostati come fa `vendor/bin/sail`, così non compaiono più gli avvisi di compose.

## 5d. Risultati (step 9)
**Canale**: `--log-teamcity php://stderr --log-junit php://stderr`.
- Lo stdout resta l'output normale per la console.
- Su stderr arrivano gli eventi TeamCity, una riga per evento, e alla fine l'XML JUnit. `StructuredStderr` li separa dagli errori veri, che vanno in console.
- Non viene scritto alcun file nel progetto e il meccanismo è identico in locale e in Docker. Verificato con PHPUnit 11.5.58 e Pest 5.3.7.
- I file grezzi vengono salvati in `Runs/<id>/`: `teamcity.log` e `junit.xml`.

**Abbinamento agli ID** (`ResultMatcher`):
- **PHPUnit**: dal `locationHint` `php_qn://<file>::\Classe::metodo` in TeamCity; da `file`, `class` e `name` in JUnit.
- **Pest in diretta**: TeamCity riporta solo nomi trasformati (`__pest_evaluable_…`) e un `locationHint` dentro `vendor/`. TestDeck ricalcola lo stesso nome dai test scoperti, con le regole di `Str::evaluable` e `Str::describe` di Pest (verificate sul sorgente), e la classe `P\Tests\…` → `tests/…`.
- **Pest in JUnit**: `file="tests/X.php::<descrizione>"`, con i backtick dei describe rimossi.
- I percorsi assoluti vengono resi relativi rispetto alla root vista dal processo (locale o `containerPath`).

**Stati**: JUnit è la fonte finale, ma appiattisce alcune informazioni che TeamCity conserva.

| Caso | TeamCity | JUnit | TestDeck |
|---|---|---|---|
| passato | testFinished | nessun figlio | passed |
| fallito | testFailed | `<failure>` | failed (con expected/actual da TeamCity) |
| eccezione | testFailed `Exception: …` | `<error>` | error |
| skipped | testIgnored senza details | `<skipped/>` | skipped |
| incomplete | testIgnored con details | `<skipped/>` | incomplete |
| todo (Pest) | testIgnored `__TODO__` | `<skipped/>` | incomplete ("Todo") |
| risky | testFailed con details vuoti | nessun figlio | risky |
| run interrotto | testStarted senza fine | assente | cancelled (Stop) / error (runner morto) |

- **Dataset**: un esito per caso (` with data set …`). Il nodo del test mostra lo stato peggiore.
- **Fixture**: output reale in `Tests/Fixtures/output/{phpunit-11.5,pest-5.3}`, con i percorsi normalizzati in `/project`. Da aggiungere quando disponibili: PHPUnit 10/12, Pest 2/3.

## 5e. Coverage (step 14)
- **Comando**: `--coverage-clover php://stderr`. Su stderr arrivano in fila il documento JUnit (`<testsuites>`) e quello Clover (`<coverage>`). `StructuredStderr` riconosce ogni documento XML dal suo elemento radice. Niente file nel progetto, e funziona allo stesso modo in locale e in Docker: verificato con PHPUnit 11.5 + Xdebug sia in locale sia in un container `sail-8.4/app`.
- **Xdebug**: raccoglie la coverage solo con `XDEBUG_MODE=coverage`, che TestDeck imposta se il profilo non lo definisce. PCOV ignora la variabile.
- **Report vuoto**: phpunit.xml senza `<source><include>` (regola di discovery `phpunit-no-source`) oppure PHP senza driver di coverage. La console spiega quale delle due manca.
- I file mai eseguiti compaiono a 0% (PHPUnit 10+ include tutti i file di `<source>`).

## 6. Driver futuri (Fase 2)

| Driver | Output strutturato | Categoria |
|---|---|---|
| Vitest | `--reporter=json` / `junit` | testing |
| Jest | `--json`, `jest-junit` | testing |
| Playwright | `--reporter=json,junit`, trace e artifact | testing / browser |
| Cypress | reporter `junit` / `mochawesome` | testing / browser |
| Laravel Dusk | JUnit (PHPUnit) + screenshot | browser |
| Pest Browser | JUnit (Pest) | browser |
| PHPStan / Larastan | `--error-format=json` | codeQuality |
| Pint | `--test --format=json` | codeQuality |
| PHP_CodeSniffer | `--report=json` | codeQuality |
| ESLint / Prettier | `-f json` / `--check` | codeQuality |

Per i driver codeQuality, `TestResult` viene sostituito da `QualityIssue` (file, riga, regola, severità), mentre l'infrastruttura di esecuzione resta la stessa.
