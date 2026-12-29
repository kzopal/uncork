// 32-bit benchmark for the build machine: x87 maths, then a Direct3D 9 scene with many small draws,
// each with matrices computed on the x87 unit, the way games from around 2008 work.
#include <windows.h>
#include <d3d9.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static double now(void) { LARGE_INTEGER f, c; QueryPerformanceFrequency(&f); QueryPerformanceCounter(&c); return (double)c.QuadPart / f.QuadPart; }

static void rotate(float *m, float a, float x, float y) {
    float s = (float)sin(a), c = (float)cos(a);
    float r[16] = { c, s, 0, 0, -s, c, 0, 0, 0, 0, 1, 0, x, y, 0.5f, 1 }, t[16];
    for (int k = 0; k < 6; k++) {
        for (int i = 0; i < 4; i++) for (int j = 0; j < 4; j++) {
            float v = 0; for (int n = 0; n < 4; n++) v += r[i * 4 + n] * (n == j ? 1.0f : 0.0f);
            t[i * 4 + j] = v;
        }
        memcpy(r, t, sizeof r);
    }
    memcpy(m, r, sizeof r);
}

int main(void) {
    double t = now(); volatile double sum = 0;
    for (int i = 1; i <= 1000000; i++) sum += sqrt(sin(i * 0.001) + 2.0) / (i + 0.5);
    printf("BENCH x87 loop: %.0f ms\n", (now() - t) * 1000); fflush(stdout);

    HWND w = CreateWindowA("STATIC", "bench", WS_OVERLAPPEDWINDOW | WS_VISIBLE, 50, 50, 960, 600, 0, 0, 0, 0);
    IDirect3D9 *d3d = Direct3DCreate9(D3D_SDK_VERSION);
    if (!d3d) { printf("BENCH d3d9: no Direct3D\n"); return 0; }
    D3DADAPTER_IDENTIFIER9 id; IDirect3D9_GetAdapterIdentifier(d3d, 0, 0, &id); printf("BENCH gpu: %s\n", id.Description);
    D3DPRESENT_PARAMETERS pp = { 960, 600, D3DFMT_X8R8G8B8, 1, 0, 0, D3DSWAPEFFECT_DISCARD, w, TRUE, TRUE, D3DFMT_D24S8, 0, 0, D3DPRESENT_INTERVAL_IMMEDIATE };
    IDirect3DDevice9 *dev; HRESULT hr = IDirect3D9_CreateDevice(d3d, 0, D3DDEVTYPE_HAL, w, D3DCREATE_HARDWARE_VERTEXPROCESSING, &pp, &dev);
    if (FAILED(hr)) { printf("BENCH d3d9: CreateDevice failed %08lx\n", hr); return 0; }
    struct { float x, y, z; DWORD c; } v[3] = { { -.03f, -.03f, 0, 0xffff0000 }, { .03f, -.03f, 0, 0xff00ff00 }, { 0, .03f, 0, 0xff0000ff } }, *p;
    IDirect3DVertexBuffer9 *vb; IDirect3DDevice9_CreateVertexBuffer(dev, sizeof v, D3DUSAGE_WRITEONLY, D3DFVF_XYZ | D3DFVF_DIFFUSE, D3DPOOL_MANAGED, &vb, 0);
    IDirect3DVertexBuffer9_Lock(vb, 0, 0, (void **)&p, 0); memcpy(p, v, sizeof v); IDirect3DVertexBuffer9_Unlock(vb);
    IDirect3DDevice9_SetRenderState(dev, D3DRS_LIGHTING, FALSE); IDirect3DDevice9_SetRenderState(dev, D3DRS_CULLMODE, D3DCULL_NONE);
    int frames = 0; double start = now(), warm = start;
    while (now() - start < 8) {
        MSG m; while (PeekMessageA(&m, 0, 0, 0, PM_REMOVE)) DispatchMessageA(&m);
        IDirect3DDevice9_Clear(dev, 0, 0, D3DCLEAR_TARGET | D3DCLEAR_ZBUFFER, 0xff203040, 1, 0);
        IDirect3DDevice9_BeginScene(dev);
        IDirect3DDevice9_SetFVF(dev, D3DFVF_XYZ | D3DFVF_DIFFUSE); IDirect3DDevice9_SetStreamSource(dev, 0, vb, 0, sizeof v[0]);
        for (int i = 0; i < 1000; i++) {
            float mat[16]; rotate(mat, frames * .02f + i, (i % 40) / 20.f - 1, (i / 40) / 12.5f - 1);
            IDirect3DDevice9_SetTransform(dev, D3DTS_WORLD, (D3DMATRIX *)mat);
            IDirect3DDevice9_DrawPrimitive(dev, D3DPT_TRIANGLELIST, 0, 1);
        }
        IDirect3DDevice9_EndScene(dev); IDirect3DDevice9_Present(dev, 0, 0, 0, 0);
        if (++frames == 10) { warm = now(); }
    }
    printf("BENCH d3d9: %.1f fps\n", (frames - 10) / (now() - warm)); fflush(stdout);
    return 0;
}
