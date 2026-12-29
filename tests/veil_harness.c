/* Runs the game's own per-model visibility function (0x42E850) with the see-through hook patched in.
 * usage: veil_harness FFXII_TZA.exe stub.bin stub_base hook veiled */
#define _GNU_SOURCE
#include <math.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <ucontext.h>
#include <unistd.h>

#define F(a) (*(float *)(uintptr_t)(a))
#define U(a) (*(uint32_t *)(uintptr_t)(a))
#define Q(a) (*(uint64_t *)(uintptr_t)(a))
#define API __attribute__((ms_abi))

static unsigned char *slurp(const char *p, long *n) {
  FILE *f = fopen(p, "rb"); if (!f) { perror(p); exit(2); }
  fseek(f, 0, SEEK_END); *n = ftell(f); rewind(f);
  unsigned char *b = malloc(*n); if (fread(b, 1, *n, f) != (size_t)*n) exit(2);
  fclose(f); return b;
}
static void map(uintptr_t at, size_t n) {
  if (mmap((void *)at, n, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0)
      != (void *)at) { perror("mmap"); exit(2); }
}
static void crashed(int sig, siginfo_t *i, void *u) {
  printf("FAIL signal %d at rip %#llx, address %p\n", sig, ((ucontext_t *)u)->uc_mcontext.gregs[REG_RIP], i->si_addr);
  _exit(1);
}
static void redirect(uintptr_t at, void *to) {
  unsigned char code[12] = {0x48, 0xb8}; memcpy(code + 2, &to, 8); code[10] = 0xff; code[11] = 0xe0;
  memcpy((void *)at, code, 12);
}
static API uint64_t zero(void) { return 0; }
static API float one(void) { return 1; }
static API float root(float x) { return sqrtf(x); }
static API double rootd(double x) { return sqrt(x); }
static int bad;
static void check(const char *what, int ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); bad |= !ok; }

static unsigned char models[0x740 * 256];
/* The game's own product of the fade channels, which it draws the model with. */
static float opacity(unsigned char *m) {
  ((void (API *)(void *, void *))0x3e4240)(m, 0);
  return *(int16_t *)(m + 0x4b4) / 4096.0f;
}
/* The channel whose shader drops the character. */
static int cut(unsigned char *m) { return U((uintptr_t)m + 0x730) || ((int (API *)(void *, int))0x3e48e0)(m, 4) < 4090; }

int main(int c, char **v) {
  if (c != 6) return 2;
  setvbuf(stdout, NULL, _IONBF, 0);
  struct sigaction sa = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO};
  sigaction(SIGSEGV, &sa, 0); sigaction(SIGILL, &sa, 0);
  long n, size; unsigned char *exe = slurp(v[1], &n), *stub = slurp(v[2], &size);
  uintptr_t base = 0x120000, sb = strtoul(v[3], 0, 16), hook = strtoul(v[4], 0, 16), veiled = strtoul(v[5], 0, 16);
  uint32_t pe = *(uint32_t *)(exe + 0x3c);
  map(base, (*(uint32_t *)(exe + pe + 24 + 56) + 0xfff) & ~0xfffu); map(sb, 0x10000);
  unsigned char *s = exe + pe + 24 + *(uint16_t *)(exe + pe + 20);
  for (int i = *(uint16_t *)(exe + pe + 6); i--; s += 40)
    memcpy((void *)(base + *(uint32_t *)(s + 12)), exe + *(uint32_t *)(s + 20), *(uint32_t *)(s + 16));
  memcpy((void *)sb, stub, size);

  /* What surrounds the decision: event state, measurements, matrices, visibility. */
  redirect(0x5c5230, zero); redirect(0x3e4b50, zero); redirect(0x3e5fa0, zero); redirect(0x3e4dd0, one);
  redirect(0x3e56a0, zero); redirect(0x46d350, zero); redirect(0x421010, zero);
  redirect(0x861f14, root); redirect(0x861f5c, rootd);
  Q(0x22c6f28) = (uint64_t)models;
  *(uint16_t *)(models + 0x4882c) = 0xffff;
  unsigned char *a = models + 0x740 * 3, *b = models + 0x740 * 4;
  void (API *reset)(void *) = (void *)0x3e5d30, (API *frame)(void *) = (void *)0x42e850;
  *(uint16_t *)a = 3; *(uint16_t *)b = 4; reset(a); reset(b);
  for (int i = 0; i < 10; i++) *(uint64_t *)(a + 0x4c0 + 8 * i) = *(uint64_t *)(b + 0x4c0 + 8 * i) = 0x1000;

  frame(a); check("unpatched game code runs and draws the model solid", opacity(a) == 1);
  unsigned char plain[0x740]; memcpy(plain, a, sizeof plain);

  uint8_t jmp[6] = {0xe9, 0, 0, 0, 0, 0x90}; int32_t rel = hook - (0x42ec90 + 5);
  memcpy(jmp + 1, &rel, 4); memcpy((void *)0x42ec90, jmp, 6);
  frame(a); check("with nobody chosen the hook changes nothing", !memcmp(plain, a, sizeof plain));

  Q(veiled + 0x30) = (uint64_t)a; F(veiled + 0x38) = 0.3f;
  for (int i = 0; i < 60; i++) { frame(a); frame(b); }
  printf("     chosen %.3f, other %.3f\n", opacity(a), opacity(b));
  check("a chosen model reaches its opacity", fabsf(opacity(a) - 0.3f) < 0.02f);
  check("without the shader that drops it", !cut(a));
  check("another model stays solid", opacity(b) == 1);

  float last = opacity(a), most = 0;
  for (int i = 0; i < 40; i++) {
    F(veiled + 0x38) = 0.3f + 0.7f * i / 39; frame(a);
    float now = opacity(a); if (fabsf(now - last) > most) most = fabsf(now - last); last = now;
  }
  printf("     largest step %.3f\n", most);
  check("it follows a slow change in small steps", most < 0.05f);
  F(veiled + 0x38) = 1;
  for (int i = 0; i < 60; i++) frame(a);
  check("a model no longer chosen is solid again", opacity(a) > 0.998f);
  return bad;
}
