#!/usr/bin/env bash
# KIT RDAgent v2 - verification locale deterministe des correctifs A, B, C, D
# Ce kit ne contient pas le code de RDAgent : il prouve que chaque correctif
# propose fonctionne, avec des programmes C++ reels et des cas de test fixes.
set -u
D=${1:-/tmp/kit-rdagent}; rm -rf "$D"; mkdir -p "$D"; cd "$D"
command -v g++ >/dev/null || { echo "MANQUE g++ -> sudo apt install -y g++"; exit 1; }
STD=c++23; echo 'int main(){}'>t.cpp; g++ -std=c++23 t.cpp -o t 2>/dev/null || STD=c++20
CXX="g++ -std=$STD -O1 -g -Wall"
PASS=0; FAIL=0; RES=""
ok(){ echo "  OK    $1"; PASS=$((PASS+1)); RES="$RES|OK:$1"; }
ko(){ echo "  ECHEC $1"; FAIL=$((FAIL+1)); RES="$RES|KO:$1"; }

# ---------- B1 : memoire (ASan + UBSan) ----------
echo "== B1 : bugs memoire detectes (AddressSanitizer / UBSan) =="
cat > mem.cpp <<'C'
#include <memory>
#include <vector>
#include <cstring>
#include <cstdio>
#include <climits>
#include <string>
struct Etat{int flags=7;};
int main(int c,char**v){ std::string m=c>1?v[1]:"";
  if(m=="uaf"){ Etat*e=new Etat; delete e; return e->flags; }
  if(m=="overflow"){ volatile int*t=new int[8]; t[8]=1; int r=t[8]; delete[] t; return r; }
  if(m=="intover"){ volatile int x=INT_MAX; x=x+1; return x>0; }
  auto e=std::make_unique<Etat>(); std::vector<int> t(8); t.at(7)=e->flags; std::printf("%d\n",t[7]); }
C
$CXX -O0 -fsanitize=address,undefined -fno-sanitize-recover=all mem.cpp -o mem
for cas in "uaf:heap-use-after-free" "overflow:heap-buffer-overflow" "intover:signed integer overflow"; do
  ./mem ${cas%%:*} >/dev/null 2>s.log; grep -q "${cas#*:}" s.log && ok "B1 ${cas%%:*} detecte" || ko "B1 ${cas%%:*}"
done
./mem >/dev/null 2>s.log && [ ! -s s.log ] && ok "B1 version corrigee : 0 erreur" || ko "B1 version corrigee"

# ---------- B2 : threads (TSan) ----------
echo "== B2 : courses entre threads (ThreadSanitizer) =="
cat > race.cpp <<'C'
#include <thread>
#include <mutex>
#include <atomic>
#include <vector>
#include <cstdio>
#include <string>
long n=0; std::mutex m; std::atomic<long> a{0};
int main(int c,char**v){ std::string mode=c>1?v[1]:"mutex";
  auto f=[&]{ for(int i=0;i<100000;i++){
    if(mode=="bug") n++; else if(mode=="atomic") a++; else { std::lock_guard<std::mutex> l(m); n++; } } };
  std::vector<std::thread> t; for(int i=0;i<4;i++) t.emplace_back(f); for(auto&x:t) x.join();
  std::printf("%ld\n", mode=="atomic"?a.load():n); }
C
$CXX -fsanitize=thread race.cpp -o race
./race bug >/dev/null 2>s.log; grep -q 'data race' s.log && ok "B2 course detectee" || ko "B2 course"
for mode in mutex atomic; do R=$(./race $mode 2>s.log)
  [ "$R" = 400000 ] && ! grep -q 'data race' s.log && ok "B2 $mode : 400000 exact, 0 course" || ko "B2 $mode ($R)"; done

# ---------- A2 : isolation memoire ----------
echo "== A2 : isolation memoire (limite 200 Mo) =="
cat > mange.cpp <<'C'
#include <vector>
#include <cstdio>
#include <new>
int main(){ std::vector<char*> v; try{ for(int k=0;k<200;k++){ char*p=new char[16<<20];
  for(int i=0;i<(16<<20);i+=4096){p[i]=1;} v.push_back(p);} }
  catch(std::bad_alloc&){ return 3; } return 0; }
C
$CXX -O0 mange.cpp -o mange
if systemd-run --user --scope -q -p MemoryMax=200M -p MemorySwapMax=0 true 2>/dev/null; then
  METH=cgroup; systemd-run --user --scope -q -p MemoryMax=200M -p MemorySwapMax=0 ./mange 2>/dev/null; RC=$?
else METH=ulimit; (ulimit -v 204800; ./mange); RC=$?; fi
[ $RC -eq 137 ] || [ $RC -eq 3 ] && ok "A2 processus stoppe par $METH (code $RC), hote intact" || ko "A2 $METH code $RC"

# ---------- A1 + A3 : watchdog C++ ----------
echo "== A1+A3 : watchdog externe C++ (backoff exponentiel, mode safe) =="
cat > agent.cpp <<'C'
#include <csignal>
#include <cstdlib>
#include <cstring>
int main(){ const char*s=getenv("SAFE"); if(s&&!strcmp(s,"1")) return 0; raise(SIGSEGV); }
C
cat > watchdog.cpp <<'C'
#include <unistd.h>
#include <sys/wait.h>
#include <cstdio>
#include <cstdlib>
#include <thread>
#include <chrono>
// usage : watchdog <seuil_safe> <max_relances> <programme>
int main(int c,char**v){ int seuil=atoi(v[1]), max=atoi(v[2]); long ms=50; int crash=0;
  for(int i=1;i<=max;i++){ bool safe=crash>=seuil;
    pid_t p=fork(); if(p==0){ setenv("SAFE",safe?"1":"0",1); execl(v[3],v[3],nullptr); _exit(127);} 
    int st; waitpid(p,&st,0);
    if(WIFEXITED(st)&&WEXITSTATUS(st)==0){ printf("essai %d : demarre (%s)\n",i,safe?"mode safe":"normal"); return 0; }
    crash++; printf("essai %d : crash signal %d, relance dans %ld ms\n",i,WIFSIGNALED(st)?WTERMSIG(st):-1,ms);
    std::this_thread::sleep_for(std::chrono::milliseconds(ms)); ms=ms*2>1000?1000:ms*2; }
  printf("abandon apres %d relances -> alerte humaine\n",max); return 1; }
C
$CXX agent.cpp -o agent && $CXX watchdog.cpp -o watchdog
OUT=$(./watchdog 3 10 ./agent); echo "$OUT" | sed 's/^/        /'
[ "$(echo "$OUT" | grep -c 'crash signal 11')" = 3 ] && echo "$OUT" | grep -q 'relance dans 200 ms' && echo "$OUT" | grep -q 'mode safe' \
  && ok "A1+A3 3 crashs, backoff 50/100/200 ms, mode safe" || ko "A1+A3"
./watchdog 99 4 ./agent >w.log; grep -q 'alerte humaine' w.log && ok "A3 limite de relances respectee" || ko "A3 limite"

# ---------- C : deploiement par vagues ----------
echo "== C : porte de deploiement (99.9% pendant 24 h, rollback auto) =="
cat > gate.cpp <<'C'
#include <fstream>
#include <sstream>
#include <cstdio>
#include <string>
#include <vector>
// fichier : une ligne par vague = region + 24 mesures horaires de sante (%)
int main(int,char**v){ std::ifstream f(v[1]); std::string l; int vague=0;
  while(std::getline(f,l)){ vague++; std::istringstream s(l); std::string reg; s>>reg; double x, mn=100; int n=0;
    while(s>>x){ n++; if(x<99.0){ printf("vague %d (%s) : crash a h%d (%.1f%%) -> ROLLBACK\n",vague,reg.c_str(),n,x); return 2; } if(x<mn) mn=x; }
    if(n<24||mn<99.9){ printf("vague %d (%s) : %d h, min %.2f%% -> BLOQUE\n",vague,reg.c_str(),n,mn); return 1; }
    printf("vague %d (%s) : 24 h, min %.2f%% -> SUIVANTE\n",vague,reg.c_str(),mn); }
  printf("deploiement complet\n"); return 0; }
C
$CXX gate.cpp -o gate
h(){ local v=$1 r=""; for i in $(seq 24); do r="$r $v"; done; echo "$r"; }
{ echo "canary$(h 99.95)"; echo "europe$(h 99.99)"; echo "usa$(h 99.97)"; } > bon.txt
{ echo "canary$(h 99.95)"; echo "europe $(h 99.99 | cut -d' ' -f2-12) 97.0 $(h 99.99 | cut -d' ' -f2-12)"; echo "usa$(h 99.97)"; } > mauvais.txt
{ echo "canary $(h 99.95 | cut -d' ' -f2-11)"; } > court.txt
./gate bon.txt >g.log; [ $? = 0 ] && ok "C bon deploiement : 3 vagues passees" || ko "C bon"
./gate mauvais.txt >g.log; [ $? = 2 ] && grep -q 'vague 2 (europe).*ROLLBACK' g.log && ! grep -q usa g.log && ok "C crash en europe : rollback, usa jamais touchee" || ko "C rollback"
./gate court.txt >g.log; [ $? = 1 ] && ok "C moins de 24 h : vague suivante bloquee" || ko "C 24h"

# ---------- D : reparation priorisee et parallele ----------
echo "== D : reparation par graphe de dependances, priorite, 2 en parallele =="
cat > repare.cpp <<'C'
#include <cstdio>
#include <fstream>
#include <sstream>
#include <map>
#include <set>
#include <vector>
#include <string>
// fichier : noeud priorite(0=critique) dependances...   sortie : vagues de reparation
int main(int,char**v){ int K=2; std::ifstream f(v[1]); std::string l;
  std::map<std::string,int> pr; std::map<std::string,std::set<std::string>> dep;
  while(std::getline(f,l)){ std::istringstream s(l); std::string n,d; int p; s>>n>>p; pr[n]=p; dep[n]; while(s>>d) dep[n].insert(d); }
  std::set<std::string> fait; int vague=0;
  while(fait.size()<pr.size()){ std::set<std::pair<int,std::string>> pret;
    for(auto&[n,ds]:dep){ if(fait.count(n)) continue; bool ok=true; for(auto&d:ds) if(!fait.count(d)) ok=false; if(ok) pret.insert({pr[n],n}); }
    if(pret.empty()){ printf("CYCLE de dependances -> arret\n"); return 1; }
    printf("vague %d :",++vague); int k=0; std::vector<std::string> lot;
    for(auto&[p,n]:pret){ if(k++==K) break; lot.push_back(n); printf(" %s(p%d)",n.c_str(),p); }
    for(auto&n:lot){fait.insert(n);} printf("\n"); }
  return 0; }
C
$CXX repare.cpp -o repare
printf '%s\n' "registre 0" "basedonnees 0" "auth 1 basedonnees" "api 1 auth registre" "web 2 api" "logs 3" > parc.txt
./repare parc.txt > r.log; sed 's/^/        /' r.log
[ "$(head -1 r.log)" = "vague 1 : basedonnees(p0) registre(p0)" ] && grep -q 'vague 4 : web' r.log && ok "D critiques d'abord, dependances respectees" || ko "D ordre"
printf '%s\n' "a 0 b" "b 0 a" > cycle.txt; ./repare cycle.txt | grep -q CYCLE && ok "D cycle detecte, pas de boucle infinie" || ko "D cycle"

# ---------- Rapport ----------
echo "== RESULTAT : $PASS OK, $FAIL ECHEC =="
{ echo "kit=rdagent-v2"; echo "compilateur=$(g++ --version | head -1)"; echo "standard=$STD"; echo "noyau=$(uname -sr)"; echo "isolation=$METH"
  sha256sum *.cpp; echo "resultats=$RES"; } > rapport.txt
echo "Empreinte des resultats : $(echo "$RES" | sha256sum | cut -c1-16)"
echo "Rapport : $D/rapport.txt"
