# AppArmor-Profil für alle Container von k3s (containerd), mit zwei ergänzten Regeln.
#
# Warum: Ubuntu 26.04 setzt kernel.apparmor_restrict_unprivileged_unconfined=1. Damit
# tragen Container-Prozesse das Etikett "cri-containerd.apparmor.d//&unconfined", und
# die Signal-Regel im Profil, das containerd v2.3.7 mitbringt, passt nicht mehr: Die
# Prozesse eines Containers können sich keine Signale schicken. Postgres stand dadurch
# je fünf Minuten still, Go-Programme verlieren SIGURG (ADR 0005).
#
# Was: die Vorlage aus containerd v2.3.7-k3s1 (contrib/apparmor/template.go), so
# ausgefüllt wie containerd es auf diesem Host tut, plus die zwei Regeln aus
# containerd PR #14487. bootstrap.sh legt die Datei nach /etc/apparmor.d/ und lädt
# sie; containerd lädt sein eigenes Profil nur, wenn noch keines unter dem Namen
# geladen ist.
#
# Wann weg: sobald k3s ein containerd mit dem Fix mitbringt (k3s-io/k3s#15079).

abi <abi/3.0>,

#include <tunables/global>

profile cri-containerd.apparmor.d flags=(attach_disconnected,mediate_deleted) {
  #include <abstractions/base>

  network,
  capability,
  file,
  umount,
  # Host (privileged) processes may send signals to container processes.
  signal (receive) peer=unconfined,
  # runc may send signals to container processes.
  signal (receive) peer=runc,
  # crun may send signals to container processes.
  signal (receive) peer=crun,
  # Manager may send signals to container processes.
  signal (receive) peer=unconfined,
  # Container processes may send signals amongst themselves.
  signal (send,receive) peer=cri-containerd.apparmor.d,
  # Ergänzt (containerd PR #14487): Mit kernel.apparmor_restrict_unprivileged_unconfined=1
  # tragen die Prozesse das Etikett "cri-containerd.apparmor.d//&unconfined"; auch diese dürfen sich
  # Signale schicken.
  signal (send,receive) peer=cri-containerd.apparmor.d//&unconfined,

  deny @{PROC}/* w,   # deny write for all files directly in /proc (not in a subdir)
  # deny write to files not in /proc/<number>/** or /proc/sys/**
  deny @{PROC}/{[^1-9/],[^1-9/][^0-9/],[^1-9s/][^0-9y/][^0-9s/],[^1-9/][^0-9/][^0-9/][^0-9/]*}/** w,
  deny @{PROC}/sys/[^k]** w,  # deny /proc/sys except /proc/sys/k* (effectively /proc/sys/kernel)
  deny @{PROC}/sys/kernel/{?,??,[^s][^h][^m]**} w,  # deny everything except shm* in /proc/sys/kernel/
  deny @{PROC}/sysrq-trigger rwklx,
  deny @{PROC}/kcore rwklx,

  deny mount,

  deny /sys/[^f]*/** wklx,
  deny /sys/f[^s]*/** wklx,
  deny /sys/fs/[^c]*/** wklx,
  deny /sys/fs/c[^g]*/** wklx,
  deny /sys/fs/cg[^r]*/** wklx,
  deny /sys/firmware/** rwklx,
  deny /sys/devices/virtual/powercap/** rwklx,
  deny /sys/kernel/security/** rwklx,

  # allow processes within the container to trace each other,
  # provided all other LSM and yama setting allow it.
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d,
  # Ergänzt (containerd PR #14487): dasselbe für das Etikett mit //&unconfined.
  ptrace (trace,tracedby,read,readby) peer=cri-containerd.apparmor.d//&unconfined,
}
