# TestDeck – Design System

TestDeck **non introduce un nuovo linguaggio grafico**. Riprende quello di LaraDeck, che ha già sidebar, toolbar di sistema e pannello log, e lo integra con pochi componenti di AgentDeck. Tutto confluisce nel modulo `DeckDesign` di DeckKit.

## 1. Origine dei componenti

| Componente DeckDesign | Origine | Note |
|---|---|---|
| `DeckTheme` | LaraDeck `laradeck/UI/Theme/AppTheme.swift` (`AppTheme`) | Stessi 7 temi: Snowflake (default), Snowflake Light, Midnight, Daylight, Hackerman, Artisan, Vishal. Rimossi i colori `dump*` e `terminal*` specifici di LaraDeck, aggiunta la palette degli stati test |
| `DeckThemeStore` | LaraDeck `UI/Theme/ThemeStore.swift` | `@Observable`, persiste in UserDefaults; `.appThemed()`, `.themedToolbar()` |
| `ThemeBackground`, `GlassGradientBackground` | LaraDeck `AppTheme.swift` | Sfondo a blob animati per i temi glass |
| `DeckStyle` (ex `LaradeckTheme`) | LaraDeck `UI/Components/LaradeckTheme.swift` | `pageBackground`, `cardBackground`, `cardBorder`, `accent`, `cardCornerRadius` |
| `.deckCard()` | `laradeckCard()` | Riempimento + bordo 1pt + ombra (r 12, y 6) sui temi glass |
| `.deckOutline(accent:compact:)` | `LaradeckOutlineButtonStyle` | Pulsante `.bordered` nativo con colore opzionale |
| `.deckIcon(accent:)` | `LaradeckIconButtonStyle` | Icona 28×28 senza cornice |
| `Color(hex:)` | `UI/Components/ColorHex.swift` | |
| `StatusDot` | `UI/Components/StatusDotView.swift` | Con pulsazione per "running" |
| `NoticeBanner` | `UI/Components/NoticeBanner.swift` | warning / error / info / success. **Differenza**: sui temi scuri il testo usa tinte più chiare (i valori di LaraDeck avevano poco contrasto) |
| `HeaderBadge`, `GitBranchBadge` | `UI/Components/GitBranchBadge.swift` | |
| `DetailSection`, `.detailRow()` | `UI/Components/DetailSection.swift` | |
| `FilterField` | `UI/Components/StringFilter.swift` | |
| `LogPanel` | `UI/Logs/LogPanel.swift` | Pannello in basso ridimensionabile e richiudibile; stato in `@AppStorage` |
| `StatTile` | AgentDeck `Views/Components.swift` | LaraDeck non ha tile per i KPI. Adattato ai colori di `DeckTheme` |
| `SectionCard`, `SectionTitle` | AgentDeck `Views/Components.swift` | Titolo maiuscolo 10.5 semibold + card di righe |
| `FilterMenu`, `CountPill` | nuovo (step 9) | Filtri a capsula (accento quando attivi) e contatori colorati. La capsula sta attorno al `Menu`, perché macOS scarta lo sfondo della sua etichetta |
| `ThemeSettingsView` | LaraDeck `UI/Settings/AppearanceSettingsView.swift` | Selettore dei temi per Settings › Appearance |
| `DeckDesignGallery` | nuovo | Galleria di tutti i componenti (preview Xcode light/dark) |

**Non presi da AgentDeck**: header custom, `.gradient` / `.soft` button style, sidebar hand-made. Sarebbero incoerenti con la struttura nativa scelta.

## 1b. Icona
- Sorgente in `Design/testdeck-icon.svg` e `.png` (1024 px), dalla cartella DeckSuite-icons: "Td" verde su fondo scuro, coerente con le icone di LaraDeck e AgentDeck.
- È già impaginata secondo la griglia macOS (rettangolo di 824 px con raggio 185 su 1024), quindi le dimensioni dell'`AppIcon.appiconset` (16–512 @1x/@2x) sono generate con `sips` senza ritocchi.
- La schermata di benvenuto mostra l'icona dell'app, come lo stato vuoto di LaraDeck.

## 2. Token

Nelle app esistenti spaziature e raggi sono letterali sparsi. In DeckDesign diventano costanti, con gli stessi valori già in uso:

```swift
enum DeckMetrics {
    // Spaziature (valori ricorrenti in LaraDeck)
    static let spacingXS: CGFloat = 4
    static let spacingS:  CGFloat = 8
    static let spacingM:  CGFloat = 12
    static let spacingL:  CGFloat = 16
    static let spacingXL: CGFloat = 24
    static let rowPaddingH: CGFloat = 14
    static let rowPaddingV: CGFloat = 9
    static let pagePadding: CGFloat = 24
    // Raggi
    static let controlRadius: CGFloat = 8
    static let chipRadius: CGFloat = 6
    static let iconButtonSize: CGFloat = 28
}
// Il raggio delle card dipende dal tema: DeckStyle.cardCornerRadius (14 glass, 10 flat).
```

## 3. Palette

### Temi
Valori identici a LaraDeck. Riferimento rapido per Snowflake (dark):

| Ruolo | Valore |
|---|---|
| windowStart / header | `#0b1e3a` |
| windowEnd | `#123a6b` |
| blob | `#0b1e3a`, `#123a6b`, `#0e6e8c` |
| text / secondary | `#ffffff` / `#ffffff9e` |
| accent | `#3ba7ff` |
| border | `#ffffff1a` |
| card (glass) | `white 7%` dark, `white 60%` light |

Snowflake Light: blob `#ddefff`, `#bfe0ff`, `#c9f4f2`; testo `#111827`; accent `#3ba7ff`.

### Stati dei test (nuovo: `RunStatus` in DeckDesign, con `RunStatusIcon`; il `TestStatus` di TestDeckKit si mappa su questo)
Si usano i colori di sistema, come lo `StatusDotView` di LaraDeck, così light, dark e alto contrasto funzionano senza lavoro extra.

| Stato | Colore | SF Symbol |
|---|---|---|
| notRun | `.secondary` | `circle` |
| queued | `.secondary` | `clock` |
| running | `accent` | `arrow.triangle.2.circlepath` (animato) |
| passed | `.green` | `checkmark.circle.fill` |
| failed | `.red` | `xmark.circle.fill` |
| error | `.red` | `exclamationmark.octagon.fill` |
| skipped | `.gray` | `forward.circle` |
| incomplete | `.yellow` | `circle.lefthalf.filled` |
| risky | `.orange` | `exclamationmark.triangle.fill` |
| cancelled | `.gray` | `stop.circle` |

Per l'accessibilità il colore non basta mai da solo: ogni stato ha anche un simbolo e un `accessibilityLabel`.

## 4. Tipografia
Solo font di sistema, come entrambe le app.

| Uso | Stile |
|---|---|
| Titolo dashboard progetto | `.largeTitle.bold()` (come LaraDeck) |
| Titolo sezione / pagina | `.title2.bold()` |
| Titolo card (SectionCard) | 10.5 semibold, maiuscolo, tracking 0.3 |
| Valore KPI | 28 bold rounded, `monospacedDigit()` |
| Corpo | `.callout` / `.body` |
| Metadati | `.caption`, `secondaryText` |
| Output, stack trace, codice | `.system(.callout, design: .monospaced)` |

Il tema Hackerman applica `.fontDesign(.monospaced)` ovunque, come in LaraDeck.

## 5. Struttura della finestra

```
┌ NavigationSplitView ───────────────────────────────────────────────┐
│ Sidebar (List)     │ Toolbar: progetto · profilo · config · ▶ ■ ↻ │
│  PROJECTS          ├──────────────────────────────┬────────────────┤
│   ★ Favorites      │ Contenuto della sezione       │ Inspector      │
│   Gruppi…          │ (Overview / Explorer /        │ (.inspector)   │
│  PROJECT           │  History / Coverage …)        │ dettaglio test │
│   Overview         │                               │                │
│   Test Explorer    ├───────────────────────────────┴────────────────┤
│   History          │ LogPanel: Console · Problems                    │
│   …                │                                                 │
└────────────────────┴─────────────────────────────────────────────────┘
```

- **Sidebar**: `List(selection:)` con sezioni richiudibili e `.searchable(placement: .sidebar)`, come `SidebarView` di LaraDeck. Le voci di un progetto compaiono **solo quando la funzione esiste** (niente voci segnaposto).
- **Toolbar**: `ToolbarItem` di sistema, `.themedToolbar()`.
- **Inspector**: `.inspector(isPresented:)` nativo di macOS 14 (Tests, ⌥⌘I), aperto di default e ricordato in `@AppStorage`. Né LaraDeck né AgentDeck ne hanno uno: è l'unica differenza strutturale, motivata dal dettaglio dei test richiesto dalla specifica.
- **Bottom panel**: `LogPanel` di LaraDeck, con tab Console / Problems.
- **Sheet**: `.sheet` con padding 20–22, Cancel (`.cancelAction`) e azione primaria (`.defaultAction`), come in entrambe le app.
- **Empty state**: hero con bordo tratteggiato come `MainWindowView.emptyDetailView` di LaraDeck; `ContentUnavailableView` per liste vuote.
- **Loading**: `ProgressView` `.small` inline con etichetta ("Scanning…").
- **Notifiche**: `UNUserNotificationCenter` come `NotificationManager` di LaraDeck (fine run, fallimenti), disattivabili in Settings.
- **Settings**: `TabView` (General / Appearance / Editor / …) come `SettingsView` di LaraDeck; Appearance riusa la `ThemeCard`.

## 5b. Regole emerse dalle prove (step 9)
- I pulsanti `.deckOutline` colorati diventano **grigi neutri quando sono disabilitati**: un pulsante rosso o arancio disabilitato sembra uno stato di errore.
- Sui temi glass la console e i campi di ricerca sono **traslucidi**, mai blocchi pieni.
- Le liste dentro una card non hanno separatori tra le righe.
- **Niente larghezze massime fisse** sulle pagine: card e griglie si adattano alla finestra (griglie `.adaptive`).
- **Le sezioni del progetto sono tab dentro la pagina** (`SectionTabs`, sotto il nome del progetto, ⌘1…⌘6), non nella toolbar: con l'Inspector aperto macOS ricentra gli elementi `.principal` e il selettore si sposta. L'intestazione (nome e tab) resta fissa e scorre solo il contenuto.
- I tag di `List(selection:)` con selezione opzionale devono essere **non opzionali**. Da macOS 15 SwiftUI li incapsula da solo, e un tag opzionale diventa `T??` e non seleziona nulla.
- **Niente `fixedSize(vertical)` su testo che va a capo dentro un contenitore a larghezza flessibile con `Spacer`** (card a tutta larghezza): SwiftUI può oscillare all'infinito tra due misure e la finestra resta vuota (step 18, pagina Quality). Usare `.frame(maxWidth: .infinity, alignment: .leading)` sul testo e, se serve, `lineLimit`. Corretto anche in `NoticeBanner` (DeckKit): con un messaggio lungo bloccava la tab E2E.

## 6. Scorciatoie (iniziali)

| Azione | Tasti |
|---|---|
| Aggiungi progetto | ⌘O |
| Run selezione | ⌘R |
| Run failed | ⇧⌘R |
| Stop | ⌘. |
| Refresh / rescan | ⌥⌘R |
| Cerca | ⌘F |
| Mostra/nascondi inspector | ⌥⌘I |
| Mostra/nascondi console | ⇧⌘Y |
