// Makes engine loops for a .soundscript out of a recording of a real engine whose revs go up and down.
//
//   g++ -O2 -std=c++17 engine_loops.cpp -o engine_loops
//   ./engine_loops track in.wav cylinders from to rpm_min rpm_max
//       prints time, rpm and how sure it is, to look at before cutting
//   ./engine_loops loop in.wav cylinders out.wav rpm seconds up|down|any spread from:to:rpm_min:rpm_max [from:to:...]
//       one seamless loop at exactly that rpm, a whole number of engine cycles long. up = only where the revs rise (on the throttle), down = only where they fall
//   ./engine_loops align cylinders rpm a.wav rpm b.wav [...]
//       turns the loops of one engine, lowest revs first, so that all begin at the same point of the engine cycle: the game
//       blends neighbours, and what is not in step cancels out
//
// in.wav: 16 bit mono. How: the firing frequency is followed through the recording, the recording is played back with the speed
// that keeps the revs constant, and pieces recorded near the wanted revs that sound alike
// are joined at the same point of the engine cycle.
#include <algorithm>
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <string>
#include <vector>
using namespace std;

static int sr = 48000;
static const double HOP = 0.01;

static vector<float> load(const char* p)
{
    ifstream f(p, ios::binary);
    vector<char> b((istreambuf_iterator<char>(f)), {});
    vector<float> out;
    for (size_t i = 12; i + 8 <= b.size();)
    {
        uint32_t n; memcpy(&n, &b[i + 4], 4);
        if (!memcmp(&b[i], "fmt ", 4)) { uint16_t ch, bits; memcpy(&ch, &b[i + 10], 2); memcpy(&sr, &b[i + 12], 4); memcpy(&bits, &b[i + 22], 2); if (ch != 1 || bits != 16) { fprintf(stderr, "16 bit mono only\n"); exit(1); } }
        if (!memcmp(&b[i], "data", 4)) { n = min<uint32_t>(n, b.size() - i - 8); out.resize(n / 2); for (size_t k = 0; k < out.size(); ++k) { int16_t s; memcpy(&s, &b[i + 8 + k * 2], 2); out[k] = s / 32768.f; } break; }
        i += 8 + n + (n & 1);
    }
    return out;
}

static void save(const char* p, const vector<float>& x)
{
    ofstream f(p, ios::binary);
    auto u32 = [&](uint32_t v) { f.write((char*)&v, 4); }; auto u16 = [&](uint16_t v) { f.write((char*)&v, 2); };
    f.write("RIFF", 4); u32(36 + x.size() * 2); f.write("WAVEfmt ", 8); u32(16); u16(1); u16(1); u32(sr); u32(sr * 2); u16(2); u16(16); f.write("data", 4); u32(x.size() * 2);
    for (float v : x) u16((uint16_t)(int16_t)lrintf(clamp(v, -1.f, 1.f) * 32767.f));
}

static void fft(vector<complex<float>>& a)
{
    const size_t n = a.size();
    for (size_t i = 1, j = 0; i < n; ++i) { size_t bit = n >> 1; for (; j & bit; bit >>= 1) j ^= bit; j ^= bit; if (i < j) swap(a[i], a[j]); }
    for (size_t len = 2; len <= n; len <<= 1)
    {
        const complex<float> w = polar(1.f, float(-2 * M_PI / len));
        for (size_t i = 0; i < n; i += len) { complex<float> k(1); for (size_t j = 0; j < len / 2; ++j) { auto u = a[i + j], v = a[i + j + len / 2] * k; a[i + j] = u + v; a[i + j + len / 2] = u - v; k *= w; } }
    }
}

struct Track { double t0; vector<double> rpm, sure; };

// The most likely course of the revs: every step scores all revs by the energy on the firing harmonics against that between them.
static Track follow(const vector<float>& x, int cyl, double from, double to, double lo, double hi)
{
    const int N = 1 << 15;
    const double fire = cyl / 120.0;                                   // Hz per rpm
    const double win = clamp(7.0 / (lo * fire), 0.07, 0.26);           // s
    vector<double> grid; for (double r = lo; r <= hi; r *= 1.008) grid.push_back(r);
    const int G = grid.size(), T = max(1, int((to - from) / HOP));
    vector<vector<float>> s(T, vector<float>(G));
    for (int t = 0; t < T; ++t)
    {
        vector<complex<float>> a(N);
        const long c = lrint((from + t * HOP) * sr), h = lrint(win * sr / 2);
        for (long k = -h; k < h; ++k) if (c + k >= 0 && c + k < (long)x.size()) a[k + h] = x[c + k] * float(0.5 + 0.5 * cos(M_PI * k / h));
        fft(a);
        vector<float> m(N / 2); for (int i = 0; i < N / 2; ++i) m[i] = log(abs(a[i]) + 1e-3f);
        auto at = [&](double f) { double b = f * N / sr; int i = int(b); return i + 1 < N / 2 ? m[i] + (m[i + 1] - m[i]) * float(b - i) : m.back(); };
        for (int g = 0; g < G; ++g)
        {
            double v = 0, w = 0;
            for (int n = 1; n <= 9; ++n) { const double f = grid[g] * fire * n; if (f > 1600) break; const double q = 1.0 / sqrt(n); v += q * (at(f) - 0.5 * (at(f - grid[g] * fire * 0.5) + at(f + grid[g] * fire * 0.5))); w += q; }
            s[t][g] = v / w;
        }
    }
    const int J = 4;                                                   // 3 % in a step
    vector<vector<float>> best(T, vector<float>(G)); vector<vector<int>> back(T, vector<int>(G));
    best[0] = s[0];
    for (int t = 1; t < T; ++t) for (int g = 0; g < G; ++g)
    {
        float b = -1e9; int k = g;
        for (int j = max(0, g - J); j <= min(G - 1, g + J); ++j) { const float v = best[t - 1][j] - 0.02f * abs(j - g); if (v > b) { b = v; k = j; } }
        best[t][g] = b + s[t][g]; back[t][g] = k;
    }
    Track r; r.t0 = from; r.rpm.resize(T); r.sure.resize(T);
    int g = max_element(best[T - 1].begin(), best[T - 1].end()) - best[T - 1].begin();
    for (int t = T - 1; t >= 0; --t) { r.rpm[t] = grid[g]; r.sure[t] = s[t][g]; g = back[t][g]; }
    for (int pass = 0; pass < 3; ++pass) { auto c = r.rpm; for (int t = 2; t + 2 < T; ++t) r.rpm[t] = (c[t - 2] + 2 * c[t - 1] + 3 * c[t] + 2 * c[t + 1] + c[t + 2]) / 9; }
    return r;
}

static float cubic(const vector<float>& x, double p)
{
    const long i = long(floor(p)); if (i < 1 || i + 2 >= (long)x.size()) return 0;
    const float f = float(p - i), a = x[i - 1], b = x[i], c = x[i + 1], d = x[i + 2];
    return b + 0.5f * f * (c - a + f * (2 * a - 5 * b + 4 * c - d + f * (3 * (b - c) + d - a)));
}

// Takes the last unevenness out of the revs: the strongest harmonic of the firing gets exactly the phase it has at constant revs.
static void straighten(vector<float>& y, double cycle, int cyl)
{
    const long n = y.size(), h = long(cycle * 1.5), hop = max(1L, long(cycle / 4)); const int M = int(n / hop) + 1;
    auto phase = [&](double f, long c) { complex<double> a; for (long k = max(-h, -c); k < h && c + k < n; ++k) a += polar(double(y[c + k]) * (0.5 + 0.5 * cos(M_PI * k / h)), -2 * M_PI * f * double(c + k)); return a; };
    double f = 0, top = 0;
    for (int q = 1; q <= 6; ++q) { double v = 0; for (int m = 0; m < M; m += 4) v += abs(phase(q * cyl / cycle, m * hop)); if (v > top) { top = v; f = q * cyl / cycle; } }
    for (int pass = 0; pass < 2; ++pass)
    {
        vector<double> ph(M + 1); double last = arg(phase(f, 0));
        for (int m = 1; m < M; ++m) { const double a = arg(phase(f, m * hop)); ph[m] = ph[m - 1] + clamp(remainder(a - last, 2 * M_PI), -0.4, 0.4); last = a; }
        ph[M] = ph[M - 1];
        auto late = [&](double t) { const double k = clamp(t / hop, 0.0, M - 0.001); const int i = int(k); return (ph[i] + (ph[i + 1] - ph[i]) * (k - i)) / (2 * M_PI * f); };
        vector<float> z(n); for (long u = 0; u < n; ++u) { double t = u; for (int i = 0; i < 4; ++i) t = u - late(t); z[u] = cubic(y, clamp(t, 1.0, n - 3.0)); }
        y = z;
    }
}

static int align(int argc, char** argv)
{
    const int B = 2880; vector<double> ref;
    for (int a = argc - 2; a >= 3; a -= 2)                             // from the clearest, the highest revs, down
    {
        vector<float> x = load(argv[a + 1]); const long n = x.size(); const double cycles = round(n / (120.0 / atof(argv[a]) * sr)), cycle = n / cycles;
        vector<double> w(B); for (int b = 0; b < B; ++b) for (int c = 0; c < cycles; ++c) { const double p = (c + b / double(B)) * cycle; const long i = long(p); w[b] += (x[i % n] * (1 - (p - i)) + x[(i + 1) % n] * (p - i)) / cycles; }
        double e = 1e-9; for (double v : w) e += v * v; for (double& v : w) v /= sqrt(e);
        int by = 0; double top = 1;
        if (!ref.empty()) { top = -9; for (int s = 0; s < B; ++s) { double c = 0; for (int b = 0; b < B; ++b) c += ref[b] * w[(b + s) % B]; if (c > top) { top = c; by = s; } } }
        rotate(w.begin(), w.begin() + by, w.end()); ref = w;
        rotate(x.begin(), x.begin() + min(n - 1, lrint(by * cycle / B)), x.end()); save(argv[a + 1], x);
        printf("%s: %.0f cycles, like the next one %.2f\n", argv[a + 1], cycles, top);
    }
    return 0;
}

int main(int argc, char** argv)
{
    if (argc > 5 && !strcmp(argv[1], "align")) return align(argc, argv);
    if (argc < 8) { fprintf(stderr, "see the top of engine_loops.cpp\n"); return 1; }
    const vector<float> x = load(argv[2]); const int cyl = atoi(argv[3]);
    if (!strcmp(argv[1], "track"))
    {
        const Track r = follow(x, cyl, atof(argv[4]), atof(argv[5]), atof(argv[6]), atof(argv[7]));
        for (size_t t = 0; t < r.rpm.size(); t += 5) printf("%.2f %.0f %.2f\n", r.t0 + t * HOP, r.rpm[t], r.sure[t]);
        return 0;
    }
    const double rpm = atof(argv[5]), want = atof(argv[6]), spread = atof(argv[8]); const string way = argv[7];
    const double cycle = 120.0 / rpm * sr;                             // samples of one engine cycle in the loop
    // Short pieces near the wanted revs, each with its colour: the levels of the third-octave bands, and how loud it was.
    struct Piece { int run; vector<float> x, col; double sure; };
    vector<Piece> all; int run = 0;
    for (int a = 9; a < argc; ++a)
    {
        double f, t, lo, hi; if (sscanf(argv[a], "%lf:%lf:%lf:%lf", &f, &t, &lo, &hi) != 4) return 1;
        const Track r = follow(x, cyl, f, t, lo, hi); const int T = r.rpm.size();
        for (int i = 0; i < T; ++run)
        {
            auto good = [&](int k) {
                const double slope = (r.rpm[min(T - 1, k + 4)] - r.rpm[max(0, k - 4)]) / r.rpm[k];
                return fabs(log(r.rpm[k] / rpm)) < spread && r.sure[k] > 0.35 && (way == "any" || (way == "up" ? slope > 0.004 : slope < -0.004)); };
            if (!good(i)) { ++i; continue; }
            int e = i; while (e < T && good(e)) ++e;
            vector<float> y; vector<double> sure; double p = (f + i * HOP) * sr; const double end = (f + (e - 1) * HOP) * sr;
            while (p < end) { const double k = (p / sr - f) / HOP; const int q = min(T - 2, int(k)); const double now = r.rpm[q] + (r.rpm[q + 1] - r.rpm[q]) * (k - q); y.push_back(cubic(x, p)); sure.push_back(r.sure[q]); p += rpm / now; }
            const size_t len = size_t(cycle * max(3.0, ceil(0.09 * sr / cycle)));
            for (size_t k = 0; k + len <= y.size(); k += len)
            {
                Piece c; c.run = run; c.x.assign(y.begin() + k, y.begin() + k + len); c.sure = 0; for (size_t j = k; j < k + len; ++j) c.sure += sure[j] / len;
                vector<complex<float>> F(1 << 15); for (size_t j = 0; j < min(len, F.size()); ++j) F[j] = c.x[j] * float(0.5 - 0.5 * cos(2 * M_PI * j / len));
                fft(F);
                double sum = 1e-9; vector<double> band;
                for (double g = 50; g < 5000; g *= 1.26) { double v = 1e-9; for (int j = int(g * F.size() / sr); j < g * 1.26 * F.size() / sr; ++j) v += norm(F[j]); band.push_back(v); sum += v; }
                for (double v : band) c.col.push_back(float(10 * log10(v / sum + 1e-4)));
                c.col.push_back(float(5 * log10(sum / len)));
                all.push_back(c);
            }
            i = e;
        }
    }
    if (all.empty()) { fprintf(stderr, "%s: nothing near %.0f rpm\n", argv[4], rpm); return 2; }
    // Only pieces that sound alike go into one loop, or it would pulse: the closest group, rather clear, loud and long;
    // a shorter even loop is better than a long one that is not.
    const size_t most = min(all.size(), size_t(ceil(want * sr / all[0].x.size())) + 1), least = min(most, size_t(ceil(0.55 * sr / all[0].x.size())) + 1);
    auto apart = [&](const Piece& p, const Piece& q) { double d = 0; for (size_t i = 0; i < p.col.size(); ++i) d += (p.col[i] - q.col[i]) * (p.col[i] - q.col[i]); return sqrt(d / p.col.size()); };
    vector<int> group; double bestScore = 1e9, wide = 0;
    for (auto& c : all)
    {
        vector<pair<double, int>> d; for (size_t i = 0; i < all.size(); ++i) d.push_back({apart(c, all[i]), int(i)});
        sort(d.begin(), d.end()); size_t need = least; while (need < most && d[need].first < 3.6) ++need;
        double score = -2.0 * need / most; for (size_t i = 0; i < need; ++i) score += (d[i].first - 3 * all[d[i].second].sure - 0.3 * all[d[i].second].col.back()) / need;
        if (score < bestScore) { bestScore = score; group.clear(); wide = d[need - 1].first; for (size_t i = 0; i < need; ++i) group.push_back(d[i].second); }
    }
    sort(group.begin(), group.end());
    vector<vector<float>> parts;
    for (size_t i = 0; i < group.size(); ++i)
        if (i && group[i] == group[i - 1] + 1 && all[group[i]].run == all[group[i - 1]].run) parts.back().insert(parts.back().end(), all[group[i]].x.begin(), all[group[i]].x.end());
        else parts.push_back(all[group[i]].x);
    vector<int> order(parts.size()); for (size_t i = 0; i < order.size(); ++i) order[i] = i;
    // An even loudness, slowly: the revs of a rev are not equally loud.
    double power = 0; size_t cnt = 0; for (auto& p : parts) for (float v : p) power += v * v, ++cnt;
    const double level = sqrt(power / cnt);
    for (auto& p : parts)
    {
        const long h = long(cycle * 1.5); vector<double> sum(p.size() + 1); for (size_t i = 0; i < p.size(); ++i) sum[i + 1] = sum[i] + p[i] * p[i];
        vector<float> q(p.size());
        for (long i = 0; i < (long)p.size(); ++i) { const long a = max(0L, i - h), b = min((long)p.size(), i + h); q[i] = p[i] * float(clamp(level / (sqrt((sum[b] - sum[a]) / (b - a)) + 1e-6), 0.3, 3.5)); }
        p = q;
    }
    // Joined where they fit best within one cycle, so that the firing goes on evenly.
    const long X = long(cycle * 0.9);
    auto fit = [&](const vector<float>& a, long at, const vector<float>& b) {
        double top = -1e9; long pos = 0;
        for (long s = 0; s + X < (long)b.size() && s < long(cycle) + 1; ++s) { double c = 0, e = 1e-9; for (long k = 0; k < X; k += 3) { c += a[at + k] * b[s + k]; e += b[s + k] * b[s + k]; } c /= sqrt(e); if (c > top) { top = c; pos = s; } }
        return pos; };
    auto join = [&](vector<float>& a, const vector<float>& b) {
        const long at = long(a.size()) - X, s = fit(a, at, b); if (at < 0) return;
        for (long k = 0; k < X; ++k) { const float w = 0.5f - 0.5f * cosf(float(M_PI) * k / X); a[at + k] = a[at + k] * (1 - w) + b[s + k] * w; }
        a.insert(a.end(), b.begin() + s + X, b.end()); };
    vector<float> y = parts[order[0]]; size_t used = 1;
    for (size_t i = 1; i < order.size() && y.size() < (want + 0.3) * sr; ++i) if ((long)parts[order[i]].size() > X * 2) { join(y, parts[order[i]]); ++used; }
    // The end runs into the beginning.
    straighten(y, cycle, cyl);
    double top = -1e9; long cut = 0;
    const long whole = long((min(double(y.size()), want * sr + cycle * 3) - X) / cycle);
    for (long k = max(1L, long(whole * 0.8)); k <= whole; ++k) { const long s = lrint(k * cycle); double c = 0, e = 1e-9; for (long i = 0; i < X; i += 2) { c += y[s + i] * y[i]; e += y[s + i] * y[s + i]; } c /= sqrt(e); if (c > top) { top = c; cut = s; } }
    if (!cut) { fprintf(stderr, "%s: too short\n", argv[4]); return 2; }
    vector<float> z(y.begin(), y.begin() + cut);
    for (long k = 0; k < X; ++k) { const float w = 0.5f - 0.5f * cosf(float(M_PI) * k / X); z[k] = y[cut + k] * (1 - w) + y[k] * w; }
    double e = 0; for (float v : z) e += v * v; e = sqrt(e / z.size()); float peak = 0; for (float& v : z) { v *= float(0.17 / e); peak = max(peak, fabsf(v)); }
    if (peak > 0.97f) for (float& v : z) v = fabsf(v) < 0.6f ? v : copysignf(0.6f + 0.37f * tanhf((fabsf(v) - 0.6f) / 0.37f), v);
    save(argv[4], z);
    printf("%s: %.0f rpm, %.2f s, %zu joins, %zu of %zu pieces, up to %.1f dB apart\n", argv[4], rpm, z.size() / double(sr), used, group.size(), all.size(), wide);
}
