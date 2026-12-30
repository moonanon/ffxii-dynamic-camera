/* Runs the game's own camera function, with the mod's hook patched in, outside the game.
 * usage: hook_harness FFXII_TZA.exe stub.bin stub_base hook gameplay active poses reached swept probed probed_state focus zoom zoom_hook */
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
#define SLOT 0x2097520u
#define RING 0x2aed630u

static unsigned char *slurp(const char *p, long *n) {
  FILE *f = fopen(p, "rb"); if (!f) { perror(p); exit(2); }
  fseek(f, 0, SEEK_END); *n = ftell(f); rewind(f);
  unsigned char *b = malloc(*n); if (fread(b, 1, *n, f) != (size_t)*n) exit(2);
  fclose(f); return b;
}
static void *map(uintptr_t at, size_t n) {
  void *p = mmap((void *)at, n, PROT_READ | PROT_WRITE | PROT_EXEC,
                 MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
  if (p != (void *)at) { perror("mmap"); exit(2); }
  return p;
}
static void crashed(int sig, siginfo_t *i, void *u) {
  ucontext_t *x = u;
  if (x->uc_mcontext.gregs[REG_RIP] >= 0x5000000000 && x->uc_mcontext.gregs[REG_RIP] < 0x5010000000)
    printf("unbound import: %s\n", (char *)(uintptr_t)(x->uc_mcontext.gregs[REG_RIP] - 0x5000000000 + 0x120000 + 2));
  printf("FAIL signal %d at rip %#llx, address %p\n", sig, x->uc_mcontext.gregs[REG_RIP], i->si_addr);
  _exit(1);
}
static int bad;
/* The C runtime functions the camera code imports; anything else is left unbound and would fault. */
static __attribute__((ms_abi)) float w_sqrtf(float x) { return sqrtf(x); }
static __attribute__((ms_abi)) float w_sinf(float x) { return sinf(x); }
static __attribute__((ms_abi)) float w_cosf(float x) { return cosf(x); }
static __attribute__((ms_abi)) float w_tanf(float x) { return tanf(x); }
static __attribute__((ms_abi)) void *w_malloc(size_t n) { return calloc(1, n); }
static __attribute__((ms_abi)) void *w_memset(void *p, int v, size_t n) { return memset(p, v, n); }
static __attribute__((ms_abi)) void *w_memcpy(void *p, const void *q, size_t n) { return memcpy(p, q, n); }
static void bind(uintptr_t base, uint32_t dir) {
  for (uint32_t *d = (void *)(base + dir); d[3]; d += 5) {
    uint64_t *slot = (void *)(base + d[4]);
    for (; *slot; slot++) {
      if (*slot >> 63) continue;
      const char *name = (char *)(base + *slot + 2);
      if (!strcmp(name, "sqrtf")) *slot = (uint64_t)w_sqrtf;
      else if (!strcmp(name, "sinf")) *slot = (uint64_t)w_sinf;
      else if (!strcmp(name, "cosf")) *slot = (uint64_t)w_cosf;
      else if (!strcmp(name, "tanf")) *slot = (uint64_t)w_tanf;
      else if (!strcmp(name, "malloc")) *slot = (uint64_t)w_malloc;
      else if (!strcmp(name, "memset")) *slot = (uint64_t)w_memset;
      else if (!strcmp(name, "memcpy")) *slot = (uint64_t)w_memcpy;
      else *slot += 0x5000000000;   /* unmapped, so a call faults and crashed() names it */
    }
  }
}
/* Stand-ins for the map's collision object and the wall sweep: a wall halfway along the way. */
static uint64_t collision;
static int sweeps, sweep_ok, probe_ok;
static __attribute__((ms_abi)) void *get_collision(int which) { return which ? 0 : &collision; }
static __attribute__((ms_abi)) int sweep(void *c, float *out, float *from, float *to, uint16_t mask, float radius) {
  sweeps++;
  int ok = c == &collision && from[0] == 9 && from[2] == 7 && from[3] == 1 && to[3] == 1
          && mask == 0 && radius == 0.27f && !((uintptr_t)__builtin_frame_address(0) & 15);
  if (sweeps == 1) sweep_ok = ok && to[0] == 5 && to[1] == 6; else probe_ok = ok && to[0] == 1 && to[1] == 2 && to[2] == 5;
  for (int i = 0; i < 4; i++) out[i] = (from[i] + to[i]) / 2;
  __asm__ volatile("" ::: "xmm6");
  return 1;
}
static int focus_mode, focus_calls; static float focus_distance;
static __attribute__((ms_abi)) void set_focus(int mode, float distance, float *point) {
  focus_calls++; focus_mode = point || ((uintptr_t)__builtin_frame_address(0) & 15) ? -1 : mode; focus_distance = distance;
}
static void redirect(uintptr_t at, void *to) {
  unsigned char code[12] = {0x48, 0xb8}; memcpy(code + 2, &to, 8); code[10] = 0xff; code[11] = 0xe0;
  memcpy((void *)at, code, 12);
}
static void check(const char *what, int ok) { printf("%s %s\n", ok ? "ok  " : "FAIL", what); bad |= !ok; }
static int near(float a, float b) { return fabsf(a - b) < 1e-3f; }

int main(int c, char **v) {
  if (c != 15) return 2;
  setvbuf(stdout, NULL, _IONBF, 0);
  struct sigaction sa = {.sa_sigaction = crashed, .sa_flags = SA_SIGINFO};
  sigaction(SIGSEGV, &sa, 0); sigaction(SIGILL, &sa, 0);
  long n, m; unsigned char *exe = slurp(v[1], &n), *stub = slurp(v[2], &m);
  uintptr_t base = 0x120000, sb = strtoul(v[3], 0, 16), hook = strtoul(v[4], 0, 16);
  uint32_t gameplay = strtoul(v[5], 0, 16), active = strtoul(v[6], 0, 16), poses = strtoul(v[7], 0, 16),
           reached = strtoul(v[8], 0, 16), swept = strtoul(v[9], 0, 16), probed = strtoul(v[10], 0, 16), probed_state = strtoul(v[11], 0, 16), focus = strtoul(v[12], 0, 16), zoom = strtoul(v[13], 0, 16);
  uintptr_t zoom_hook = strtoul(v[14], 0, 16);
  uint32_t pe = *(uint32_t *)(exe + 0x3c), size = *(uint32_t *)(exe + pe + 24 + 56);
  map(base, (size + 0xfff) & ~0xfffu); map(sb, 0x10000);
  unsigned char *s = exe + pe + 24 + *(uint16_t *)(exe + pe + 20);
  for (int i = *(uint16_t *)(exe + pe + 6); i--; s += 40)
    memcpy((void *)(base + *(uint32_t *)(s + 12)), exe + *(uint32_t *)(s + 20), *(uint32_t *)(s + 16));
  bind(base, *(uint32_t *)(exe + pe + 24 + 120));
  memcpy((void *)sb, stub, m);

  /* "Is the debug camera on?" would start the whole application object; answer no. */
  memcpy((void *)0x181dd0, "\x31\xc0\xc3", 3);

  void (__attribute__((ms_abi)) *frame)(int) = (void *)0x259820;
  U(0x2098dec) = 4;                      /* slot 2 active */
  uint32_t cam = SLOT + 0x20;
  U(SLOT + 0xf0) = 1; U(cam + 0xc0) = 2; F(cam + 8) = 0.8f;
  F(cam + 0x90) = 0; F(cam + 0x94) = 5; F(cam + 0x98) = 10; F(cam + 0xa4) = 1;
  F(cam + 0x9c) = F(cam + 0xac) = 1;

  frame(1);
  unsigned char native[0xd0]; memcpy(native, (void *)(uintptr_t)RING, 0xd0);
  check("unpatched game code runs and queues the native camera", near(F(RING + 0x98), 10));

  unsigned char before[0x110];
  uint8_t jmp[7] = {0xe9, 0, 0, 0, 0, 0x90, 0x90}; int32_t rel = hook - (0x259926 + 5);
  memcpy(jmp + 1, &rel, 4); memcpy((void *)0x259926, jmp, 7);

#define RUN() (U(RING + 0xd0) = 0, frame(1))
  RUN();
  check("inactive hook gives the renderer the identical native camera", !memcmp(native, (void *)(uintptr_t)RING, 0xd0));
  check("gameplay camera is recognised", U(gameplay) == 1);

  float p[7] = {3, 4, 20, 3, 1, 12, 1.1f}; memcpy((void *)(uintptr_t)(poses + 0x80), p, sizeof p);
  float way[12] = {9, 8, 7, 1, 5, 6, 3, 1, 1, 2, 5, 1}; memcpy((void *)(uintptr_t)(poses + 0xa0), way, sizeof way);
  memcpy(before, (void *)(uintptr_t)SLOT, 0x110); U(active) = 2; RUN();
  check("active pose reaches the renderer", near(F(RING + 0x90), 3) && near(F(RING + 0x94), 4) && near(F(RING + 0x98), 20)
        && near(F(RING + 0xa8), 12) && near(F(RING + 8), 1.1f));
  float len = sqrtf(9 + 64);
  check("view direction was rebuilt for the new pose", near(F(RING + 0x84), 3 / len) && near(F(RING + 0x88), 8 / len));
  check("native camera slot is untouched", !memcmp(before, (void *)(uintptr_t)SLOT, 0x110));

  check("without a loaded map no sweep is reported", U(swept) == 0 && U(probed_state) == 0);
  redirect(0x26e500, get_collision); redirect(0x230c00, sweep); RUN();
  check("the wall sweep gets the pose's pivot and wanted position", sweeps == 2 && sweep_ok);
  check("the sweep's result is reported", U(swept) == 2 && near(F(reached), 7) && near(F(reached + 4), 7) && near(F(reached + 8), 5));
  check("the scout's place is checked from the same pivot and reported", probe_ok && U(probed_state) == 2 && near(F(probed), 5) && near(F(probed + 4), 5) && near(F(probed + 8), 6));
  check("the pose still reaches the renderer after a sweep", near(F(RING + 0x90), 3) && near(F(RING + 0xa8), 12));

  redirect(0x1825c0, set_focus); RUN();
  check("without a focus distance the game's own focus stays", focus_calls == 1 && focus_mode == 0);
  F(focus) = 6.5f; focus_calls = 0; RUN();
  check("the focus distance is set after the game's own", focus_calls == 2 && focus_mode == 2 && near(focus_distance, 6.5f));
  check("the pose still reaches the renderer with a focus distance", near(F(RING + 0x90), 3) && near(F(RING + 0xa8), 12));

  U(active) = 0; RUN();
  check("an inactive hook leaves the focus alone", focus_mode == 0);
  check("clearing the flag restores the native camera", !memcmp(native, (void *)(uintptr_t)RING, 0xd0));

  U(active) = 2; U(0x2098dec) = 0x24;    /* slot 5, a scripted camera, takes priority */
  uint32_t ev = 0x2097300 + 5 * 0x110; memcpy((void *)(uintptr_t)ev, (void *)(uintptr_t)SLOT, 0x110);
  F(ev + 0x20 + 0x98) = 77; RUN();
  check("a scripted camera passes through while active", near(F(RING + 0x98), 77) && U(gameplay) == 0);

  /* The field of view arrives in xmm0, whoever put it there, and the game adds its own shake to it. */
  static const unsigned char add[8] = {0xf3, 0x0f, 0x58, 0x05, 0x20, 0xbc, 0x76, 0x02};
  check("the picture's field of view is where the zoom expects it", !memcmp((void *)0x382374, add, 8));
  rel = zoom_hook - (0x382374 + 5); memcpy((void *)0x382375, &rel, 4); *(unsigned char *)0x382374 = 0xe9;
  *(unsigned char *)0x38237c = 0xc3;
  float (__attribute__((ms_abi)) *draw)(float) = (void *)0x382374;
  F(0x2aedf9c) = 0.01f;
  U(gameplay) = 1; F(zoom) = 0; check("without a zoom the field of view stays", near(draw(1.05f), 1.06f));
  F(zoom) = 0.6f; check("a zoom replaces it and keeps the shake", near(draw(1.05f), 0.61f));
  U(gameplay) = 0; check("a scripted camera is not zoomed", near(draw(1.05f), 1.06f));
  return bad;
}
