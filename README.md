# MeetingIsland

En liten macOS-app som visar en nedräkning till höger om notchen när ett möte
ska börja. Den fungerar fristående, men är gjord för att sitta bredvid
AgentIsland (en separat app som inte är publik), som tar vänster sida med
Claude-användningen. Tillsammans ser de ut som en enda ö.

- Nedräkningen dyker upp 1 minut före start (30 s – 5 min går att välja). Den
  blir orange vid 0:30 och röd vid 0:15, och de sista 5 sekunderna blinkar hela
  ön rött (med "Minska rörelse" påslaget lyser den rött utan att blinka). När
  mötet börjar visas **NU**, och ön ligger kvar i 5 minuter eller tills du
  klickar Dölj.
- Möten på plats, alltså med en plats som "Rum 3" (även om de också har en
  möteslänk), dyker upp redan 15 minuter före så att du hinner gå dit. Tiden
  går att ändra i Inställningar. Klickar du Dölj så tidigt kommer de tillbaka
  till den vanliga nedräkningen.
- Håll muspekaren över ön så syns titel, tid och plats. Har mötet en Teams-,
  Zoom-, Meet- eller Webex-länk finns också en Anslut-knapp. Teams-möten öppnas
  direkt i Teams-appen, utan webbläsaren emellan (går att stänga av i
  Inställningar).
- Börjar flera möten samtidigt visar ön ett av dem och **+1**. De andra
  titlarna syns när du håller muspekaren över ön.
- *Har koll* i samma panel kvitterar mötet: nedräkningen fortsätter, men tyst,
  utan blinkning och utan puls vid NU. *Dölj* tar bort ön helt.
- **Kaosläge** (av som standard, under Inställningar → Nedräkning): ett ljud
  vid 10, 7, 4 och 1 sekunder kvar, och de sista 5 sekunderna fälls ön ut till
  ett stort blinkande kort med jättesiffror. Ett klick på kortet är samma sak
  som *Har koll*, som också tystar ljudet. Ljudet hoppas över när någon app
  använder mikrofonen, till exempel i ett samtal. MeetingIsland frågar bara
  macOS om det, spelar aldrig in och behöver ingen mikrofonbehörighet.
- Heldagshändelser, inställda möten, möten du tackat nej till och tid markerad
  som ledig hoppas över.
- Ikonen i menyraden listar pågående möten och de närmaste 12 timmarnas. Klicka
  på ett med länk för att ansluta, även om du dolt det på ön. Ikonen byter till
  ett utropstecken när kalendern inte går att läsa.

Använder du AgentIsland ska den köras med Codex avstängt, så att den bara tar vänster sida.

## Bygg och kör

```sh
./run.sh            # bygger, signerar och startar .build/MeetingIsland.app
./run.sh --install  # kopierar dessutom till ~/Applications (krävs för "Starta med macOS")
./run.sh --demo     # startar med en testnedräkning
swift test
```

Kräver macOS 15 eller senare och Xcode. `run.sh` signerar med din första
"Apple Development"-identitet, så att macOS kommer ihåg kalenderbehörigheten
mellan byggena.

## Kalenderkälla

Väljs i Inställningar.

### macOS Kalender (enklast)

Lägg till jobbkontot under **Systeminställningar → Internetkonton → Microsoft
Exchange** och godkänn kalenderåtkomsten när MeetingIsland frågar. Alla
kalendrar i appen Kalender räknas tills du stänger av dem i Inställningar.

### Outlook via Microsoft Graph

Läser kalendern direkt från Microsoft 365. Det kräver en app-registrering i
Entra ID, som görs en gång:

1. **Entra admin center → App registrations → New registration.** Namn:
   `MeetingIsland`. Supported account types: *Accounts in this organizational
   directory only*.
2. **Authentication → Add a platform → Mobile and desktop applications.** Lägg
   till `meetingisland://auth` som custom redirect URI.
3. **API permissions → Add a permission → Microsoft Graph → Delegated
   permissions →** `Calendars.Read`. Om användare inte får samtycka själva i er
   tenant behövs också *Grant admin consent*.
4. Kopiera **Application (client) ID** och **Directory (tenant) ID** från
   Overview till MeetingIslands inställningar. Välj Outlook och klicka *Logga
   in med Microsoft*.

Inloggningen är OAuth 2.0 med authorization code och PKCE, utan klienthemlighet.
Refresh-token sparas i inloggningsnyckelringen och kalendern hämtas varannan
minut. *Logga ut* tar bort token. Svaren från Graph sparas aldrig på disk.

## Nätverk och data

- **macOS Kalender:** inget nätverk, bara lokal läsning via EventKit.
- **Graph:** anrop bara till `login.microsoftonline.com` och
  `graph.microsoft.com`, med enbart läsbehörigheten `Calendars.Read`.
- Möteslänkar öppnas bara om de är https-länkar till kända mötestjänster,
  eftersom inbjudningar kan komma utifrån. Teams-länkar görs först därefter om
  till `msteams:`, och bara om de leder till ett möte.

## Licens

[MIT](LICENSE)
