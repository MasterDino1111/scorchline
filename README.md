# Scorchline

Echtzeit-Strategiespiel im Browser. Einzelspieler, Open World und Mehrspieler für bis zu vier Personen.

- `index.html`: das ganze Spiel. Der Mehrspieler steht im Abschnitt «Mehrspieler».
- `supabase.js`: Supabase-Bibliothek, wird erst geladen, wenn jemand den Mehrspieler öffnet.
- `supabase/konten.sql`: Tabellen und Funktionen für die Konten.
- Kein Build nötig. Vercel liefert die Dateien so aus, wie sie hier liegen.

Im Mehrspieler rechnet das Gerät des Gastgebers das Spiel. Supabase Realtime verbindet die Spieler, danach läuft es direkt von Gerät zu Gerät (WebRTC) oder, wenn das nicht geht, über Supabase.
