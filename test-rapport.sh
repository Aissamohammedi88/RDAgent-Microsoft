#!/usr/bin/env bash
# Test local deterministe des correctifs du rapport RDAgent (A1-A3, B1-B2)
# Ne reproduit PAS le vrai RDAgent : verifie que les correctifs proposes marchent.
set -u
D=${1:-/tmp/test-rapport}; rm -rf "$D"; mkdir -p "$D"; cd "$D"
STD=c++23; echo 'int main(){}' > t.cpp; g++ -std=c++23 t.cpp -o t 2>/dev/null || STD=c++20
command -v g++ >/dev/null || { echo "MANQUE g++ -> sudo apt install -y g++"; exit 1; }
PASS=0; FAIL=0
ok(){ echo "  OK   $1"; PASS=$((PASS+1)); }; ko(){ echo "  ECHEC $1"; FAIL=$((FAIL+1)); }

echo "== B1 : use-after-free detecte par AddressSanitizer =="
cat > uaf.cpp <<'C'
#include <memory>
#include <cstdio>
struct Etat{int flags=7;};
int main(int c,char**){
  if(c>1){ Etat*e=new Etat; delete e; return e->flags; }      // bug : UAF
  auto e=std::make_unique<Etat>(); std::printf("%d\n",e->flags); // corrige
}
C
g++ -std=$STD -g -fsanitize=address uaf.cpp -o uaf
./uaf bug >/dev/null 2>asan.log; grep -q 'heap-use-after-free' asan.log && ok "bug trouve (heap-use-after-free)" || ko "bug non detecte"
./uaf >/dev/null 2>asan2.log && ! grep -q ERROR asan2.log && ok "version corrigee : 0 erreur" || ko "version corrigee"

echo "== B2 : course entre threads detectee par ThreadSanitizer =="
cat > race.cpp <<'C'
#include <thread>
#include <mutex>
#include <cstdio>
long n=0; std::mutex m;
int main(int c,char**){ bool bug=c>1;
  auto f=[&]{ for(int i=0;i<100000;i++){ if(bug) n++; else { std::lock_guard<std::mutex> l(m); n++; } } };
  std::thread a(f), b(f); a.join(); b.join(); std::printf("%ld\n",n); }
C
g++ -std=$STD -g -O1 -fsanitize=thread race.cpp -o race
./race bug >/dev/null 2>tsan.log; grep -q 'data race' tsan.log && ok "course trouvee (data race)" || ko "course non detectee"
R=$(./race 2>tsan2.log); [ "$R" = 200000 ] && ! grep -q 'data race' tsan2.log && ok "avec mutex : 200000 exact, 0 course" || ko "avec mutex ($R)"

echo "== A2 : isolation memoire (limite 200 Mo) =="
cat > mange.cpp <<'C'
#include <vector>
#include <cstdio>
#include <new>
int main(){ std::vector<char*> v; try{ for(;;){ char*p=new char[16<<20]; for(int i=0;i<(16<<20);i+=4096)p[i]=1; v.push_back(p);} }
 catch(std::bad_alloc&){ std::printf("bloque a %zu Mo\n",v.size()*16); return 3; } }
C
g++ -std=$STD -O0 mange.cpp -o mange
OUT=$( (ulimit -v 204800; ./mange) ); RC=$?
[ $RC -eq 3 ] && ok "processus bloque ($OUT), l'hote continue" || ko "pas bloque (code $RC)"

echo "== A1+A3 : watchdog externe, backoff exponentiel, mode safe =="
cat > agent.sh <<'C'
#!/usr/bin/env bash
# plante 3 fois puis demarre en mode safe (flags coupes)
N=$(cat compteur 2>/dev/null || echo 0); echo $((N+1)) > compteur
[ "${SAFE:-0}" = 1 ] && { echo "demarre en mode safe"; exit 0; }
kill -SEGV $$
C
chmod +x agent.sh; rm -f compteur; T=0.05; DELAIS=""
for essai in 1 2 3 4 5; do
  SAFE=0; [ $essai -ge 4 ] && SAFE=1
  SAFE=$SAFE ./agent.sh >agent.log 2>&1; RC=$?
  [ $RC -eq 0 ] && break
  DELAIS="$DELAIS $T"; sleep $T; T=$(awk "BEGIN{print $T*2}")
done
[ "$(cat compteur)" = 4 ] && grep -q safe agent.log && ok "3 crashs, relances apres$DELAIS s, puis mode safe" || ko "watchdog"

echo "== RESULTAT : $PASS OK, $FAIL ECHEC =="
echo "Empreinte du resultat : $(echo "$PASS-$FAIL" | sha256sum | cut -c1-16)"
