#!/usr/bin/env bash
# rollout-measure.sh – misst den Knoten, während Apps ausgerollt werden (ADR 0005).
# Ändert nichts am System, schreibt nur nach /var/log/luna-rollout/.
#
#   rollout-measure.sh run [Minuten]   jede Minute eine Zeile, höchstens so lange
#                                      (Standard 240); rebuild-run.sh startet das
#                                      als Dienst luna-measure
#   rollout-measure.sh report          Auswertung gegen feste Kriterien; Exit 0 =
#                                      bestanden, 1 = nicht bestanden
#
# Kriterien (per Umgebung änderbar):
#   CRIT_LOAD5     Last (5 min) höchstens so hoch, Standard 2 × Kerne
#   CRIT_PSI_MEM   Speicherdruck (PSI full, avg60) höchstens so viel Prozent, Standard 5
#   CRIT_AVAIL_MB  am Ende mindestens so viel RAM verfügbar, Standard 1500
#   CRIT_API_FAIL  so oft darf der API-Server nicht antworten, Standard 0
set -uo pipefail

DIR=/var/log/luna-rollout
CSV=$DIR/measure.csv
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
CG=/sys/fs/cgroup

mb() {  # $1=Datei mit Bytes → MiB, 0 wenn sie fehlt
  local v
  v=$(cat "$1" 2>/dev/null) || v=0
  echo $(( ${v:-0} / 1048576 ))
}

stat_mb() {  # $1=cgroup $2=anon|file → MiB aus memory.stat, 0 wenn sie fehlt
  local v
  v=$(awk -v k="$2" '$1 == k { print int($2 / 1048576) }' "$CG/$1/memory.stat" 2>/dev/null) || true
  echo "${v:-0}"
}

psi() {  # $1=memory|cpu $2=full|some → avg60, 0 ohne PSI
  local v
  v=$(awk -v k="$2" '$1 == k { sub("avg60=", "", $3); print $3 }' "/proc/pressure/$1" 2>/dev/null) || true
  echo "${v:-0}"
}

# Antwortzeit des API-Servers in ms; -1 = k3s läuft noch nicht, -2 = keine Antwort
api_ms() {
  local t0 t1
  command -v kubectl >/dev/null 2>&1 && [ -r "$KUBECONFIG" ] || { echo -1; return; }
  t0=$(date +%s%N)
  if kubectl get --raw /readyz --request-timeout=10s >/dev/null 2>&1; then
    t1=$(date +%s%N)
    echo $(( (t1 - t0) / 1000000 ))
  else
    echo -2
  fi
}

# "bereit gesamt" der Argo-Apps; "-1 -1", wenn Argo CD nicht antwortet
apps() {
  kubectl -n argocd get applications.argoproj.io -o json --request-timeout=10s 2>/dev/null \
    | jq -r '"\([.items[] | select(.status.health.status == "Healthy")] | length) \(.items | length)"' 2>/dev/null \
    || echo "-1 -1"
}

sample() {
  local load1 load5 avail swap k3s k3s_swap pods sys k3s_file pods_file api a_ok a_all
  read -r load1 load5 _ < /proc/loadavg
  avail=$(awk '/^MemAvailable:/ { print int($2 / 1024) }' /proc/meminfo)
  swap=$(awk '/^SwapTotal:/ { t = $2 } /^SwapFree:/ { f = $2 } END { print int((t - f) / 1024) }' /proc/meminfo)
  # anon = belegter Speicher ohne Dateicache; memory.current zählte den Cache mit
  k3s=$(stat_mb system.slice/k3s.service anon)
  k3s_swap=$(mb $CG/system.slice/k3s.service/memory.swap.current)
  pods=$(stat_mb kubepods.slice anon)
  sys=$(( $(stat_mb system.slice anon) - k3s ))
  k3s_file=$(stat_mb system.slice/k3s.service file)
  pods_file=$(stat_mb kubepods.slice file)
  api=$(api_ms)
  if [ "$api" -ge 0 ]; then read -r a_ok a_all <<<"$(apps)"; else a_ok=-1; a_all=-1; fi
  echo "$(date +%s),$(date +%H:%M),$load1,$load5,$(psi memory full),$(psi cpu some),$avail,$swap,$k3s,$k3s_swap,$pods,$sys,$api,${a_ok:--1},${a_all:--1},$k3s_file,$pods_file"
}

run() {
  local minutes=${1:-240} end
  mkdir -p "$DIR"
  [ -f "$CSV" ] && mv -f "$CSV" "$CSV.prev"
  echo "ts,time,load1,load5,psi_mem,psi_cpu,avail_mb,swap_mb,k3s_anon_mb,k3s_swap_mb,pods_anon_mb,sys_anon_mb,api_ms,apps_ok,apps_all,k3s_file_mb,pods_file_mb" > "$CSV"
  end=$(( $(date +%s) + minutes * 60 ))
  while [ "$(date +%s)" -lt "$end" ]; do
    sample >> "$CSV"
    sleep 60
  done
}

report() {
  [ -s "$CSV" ] || { echo "Keine Messung in $CSV"; return 1; }
  awk -F, \
    -v c_load="${CRIT_LOAD5:-$(( $(nproc) * 2 ))}" -v c_psi="${CRIT_PSI_MEM:-5}" \
    -v c_avail="${CRIT_AVAIL_MB:-1500}" -v c_api="${CRIT_API_FAIL:-0}" '
    function verdict(ok) { if (!ok) fail = 1; return ok ? "ok  " : "NEIN" }
    NR == 1 { has_anon = ($0 ~ /k3s_anon_mb/); next }   # ältere Dateien zählen den Cache mit
    {
      n++
      if (n == 1) { t0 = $1; h0 = $2 }
      t1 = $1; h1 = $2
      if (n == 1 || $4 + 0 > max_load) { max_load = $4 + 0; at_load = $2 }
      if (n == 1 || $5 + 0 > max_psi)  { max_psi = $5 + 0;  at_psi = $2 }
      if ($6 + 0 > max_cpu)  { max_cpu = $6 + 0 }
      if ($8 + 0 > max_swap) { max_swap = $8 + 0 }
      if (min_avail == "" || $7 + 0 < min_avail) { min_avail = $7 + 0; at_avail = $2 }
      if ($13 + 0 >= 0) { api_seen = 1; if ($13 + 0 > max_api) max_api = $13 + 0 }
      if ($13 + 0 == -2 && api_seen) { api_fail++; if (at_api == "") at_api = $2 }
      avail[n] = $7; swp[n] = $8; k3s[n] = $9; k3s_swap[n] = $10; pods[n] = $11; sys[n] = $12
      ok[n] = $14; all[n] = $15; k3s_file[n] = $16; pods_file[n] = $17
    }
    END {
      if (n == 0) { print "Keine Messwerte"; exit 1 }
      # Endwerte: Mittel der letzten drei Zeilen
      m = (n < 3) ? n : 3
      for (i = n - m + 1; i <= n; i++) { e_avail += avail[i]; e_k3s += k3s[i]; e_ks += k3s_swap[i]; e_pods += pods[i]; e_sys += sys[i]; e_swp += swp[i]; e_kf += k3s_file[i]; e_pf += pods_file[i] }
      e_avail /= m; e_k3s /= m; e_ks /= m; e_pods /= m; e_sys /= m; e_swp /= m; e_kf /= m; e_pf /= m
      printf "Messung %s bis %s, %d Werte (%d min)\n", h0, h1, n, (t1 - t0) / 60
      printf "\n  Kriterium                       Wert            Grenze\n"
      printf "  %s API-Server ohne Antwort       %-15s höchstens %d\n", verdict(api_fail + 0 <= c_api), (api_fail + 0) " mal" (at_api != "" ? " (ab " at_api ")" : ""), c_api
      printf "  %s Last (5 min), höchster Wert   %-15s höchstens %s\n", verdict(max_load <= c_load), sprintf("%.1f (%s)", max_load, at_load), c_load
      printf "  %s Speicherdruck, höchster Wert  %-15s höchstens %s %%\n", verdict(max_psi <= c_psi), sprintf("%.1f %% (%s)", max_psi, at_psi), c_psi
      printf "  %s RAM verfügbar am Ende         %-15s mindestens %d MiB\n", verdict(e_avail >= c_avail), sprintf("%d MiB", e_avail), c_avail
      printf "\n  Weitere Werte\n"
      printf "    RAM verfügbar, niedrigster Wert  %d MiB (%s)\n", min_avail, at_avail
      printf "    CPU-Druck, höchster Wert         %.1f %%\n", max_cpu
      printf "    Swap belegt: höchstens %d MiB, am Ende %d MiB (davon k3s %d MiB)\n", max_swap, e_swp, e_ks
      printf "    API-Server, längste Antwort      %d ms\n", max_api
      if (has_anon) {
        printf "    Belegt am Ende (ohne Cache): k3s %d MiB, Pods %d MiB, übriges System %d MiB\n", e_k3s, e_pods, e_sys
        printf "    Dateicache am Ende: k3s %d MiB, Pods %d MiB\n", e_kf, e_pf
      } else {
        printf "    Am Ende (mit Dateicache): k3s %d MiB, Pods %d MiB, übriges System %d MiB\n", e_k3s, e_pods, e_sys
      }
      if (all[n] >= 0) printf "    Argo-Apps bereit am Ende         %d von %d\n", ok[n], all[n]
      printf "\n%s\n", fail ? "Ergebnis: NICHT BESTANDEN" : "Ergebnis: bestanden"
      exit fail
    }' "$CSV"
}

case "${1:-}" in
  run)    run "${2:-}" ;;
  report) report ;;
  *)      echo "Aufruf: $0 run [Minuten] | report" >&2; exit 2 ;;
esac
