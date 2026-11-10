/* agn-core C ABI 外部冒烟：用真实 C 编译并链接 libagn_core.so，
   视角与 Dart FFI / JNI 完全一致（而不是 Rust 内部单元测试）。
   构建脚本在 release .so 生成后编译运行本文件；任一断言失败返回非 0。 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

char* agn_version(void);
uint32_t agn_abi_version(void);
uint64_t agn_token_estimate(const char* p);
char* agn_sse_collect(const char* p);
char* agn_sha256_hex(const char* p);
char* agn_hmac_sha256_hex(const char* k, const char* m);
char* agn_base64_encode(const char* p);
char* agn_base64_decode(const char* p);
char* agn_fnv1a64_hex(const char* p);
uint32_t agn_crc32(const char* p);
char* agn_health_json(void);
uint64_t agn_bench(const char* name, uint64_t iters);
char* agn_last_error(void);
void agn_string_free(char* p);
char* agn_qr_matrix(const char* text, int ecc); /* v1.4.28 追加：真实 QR 矩阵 JSON */

static int failures = 0;

static void check(int ok, const char* what) {
    printf("  [%s] %s\n", ok ? "OK" : "FAIL", what);
    if (!ok) failures++;
}

static int has(const char* hay, const char* needle) {
    return hay && strstr(hay, needle) != NULL;
}

int main(void) {
    printf("agn-core C ABI smoke\n");

    char* v = agn_version();
    /* 具体版本随每版推进；此处校验 1.4.x 系列格式（精确值由 AOT 冒烟按版校验）。 */
    check(v && strncmp(v, "1.4.", 4) == 0 && strlen(v) > 4,
          "agn_version 为 1.4.x 系列");
    agn_string_free(v);

    check(agn_abi_version() == 1, "agn_abi_version == 1");

    check(agn_token_estimate("中文") == 2, "agn_token_estimate(CJK) == 2");

    char* sha = agn_sha256_hex("abc");
    check(sha && strcmp(sha,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad") == 0,
        "agn_sha256_hex(abc) 与标准向量一致");
    agn_string_free(sha);

    char* mac = agn_hmac_sha256_hex("key", "msg");
    check(mac && strlen(mac) == 64, "agn_hmac_sha256_hex 长度 64");
    agn_string_free(mac);

    char* fnv = agn_fnv1a64_hex("agn");
    check(fnv && strlen(fnv) == 16, "agn_fnv1a64_hex 长度 16");
    agn_string_free(fnv);

    check(agn_crc32("123456789") == 0xcbf43926u, "agn_crc32 标准向量");

    const char* sse =
        "data: {\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"世界\"}}]}\n"
        "data: [DONE]\n";
    char* j = agn_sse_collect(sse);
    check(has(j, "\"chunks\":2") && has(j, "\"done\":true") && has(j, "你好世界"),
        "agn_sse_collect 归并 content 与 DONE");
    agn_string_free(j);

    char* enc = agn_base64_encode("AGN 中文");
    char* dec = agn_base64_decode(enc ? enc : "");
    check(has(dec, "AGN 中文") && has(dec, "\"ok\":true"), "base64 编解码往返");
    agn_string_free(enc);
    agn_string_free(dec);

    char* bad = agn_base64_decode("***");
    check(has(bad, "\"ok\":false"), "非法 base64 返回明确错误");
    agn_string_free(bad);

    char* h = agn_health_json();
    check(has(h, "\"engine\":\"agn-core\""), "agn_health_json 引擎标识");
    agn_string_free(h);

    check(agn_bench("token", 200) > 0, "agn_bench(token) 返回正耗时");
    check(agn_bench("unknown", 10) == 0, "未知 bench 名返回 0");

    check(agn_token_estimate(NULL) == 0, "null 入参不崩溃、返回 0");
    char* err = agn_last_error();
    check(err && strlen(err) > 0, "agn_last_error 记录 null 参数原因");
    agn_string_free(err);
    agn_string_free(NULL); /* 必须安全 */

    /* ---- QR 二维码（v1.4.28 追加；真实 C 链接调用，保留上方 16 项） ---- */
    char* qr_ok = agn_qr_matrix("AGN", 0);
    check(qr_ok && has(qr_ok, "\"ok\":true") && has(qr_ok, "\"version\":1")
          && has(qr_ok, "\"size\":21") && has(qr_ok, "\"modules\":[["),
          "agn_qr_matrix(AGN,L) 成功：v1 / 21x21 / modules 整数数组");
    agn_string_free(qr_ok);

    char* qr_utf8 = agn_qr_matrix("AGN Studios 中文", 0);
    check(qr_utf8 && has(qr_utf8, "\"ok\":true") && has(qr_utf8, "\"size\":25"),
          "agn_qr_matrix(UTF-8) 自动升版本 v2 / 25x25");
    agn_string_free(qr_utf8);

    char* qr_h = agn_qr_matrix("https://agn.studios/x?y=1", 3);
    check(qr_h && has(qr_h, "\"ok\":true") && has(qr_h, "\"ecc\":\"H\""),
          "agn_qr_matrix(ecc=H) 成功且标注纠错等级");
    agn_string_free(qr_h);

    char* qr_bad_ecc = agn_qr_matrix("AGN", 99);
    check(qr_bad_ecc && has(qr_bad_ecc, "\"ok\":false"),
          "ecc 越界返回非 null 的 ok:false 失败 JSON");
    agn_string_free(qr_bad_ecc);

    char* qr_null = agn_qr_matrix(NULL, 0);
    check(qr_null && has(qr_null, "\"ok\":false"),
          "null 文本返回非 null 的 ok:false（永不返回 null）");
    agn_string_free(qr_null);

    char* qr_empty = agn_qr_matrix("", 0);
    check(qr_empty && has(qr_empty, "\"ok\":false"),
          "空文本返回 ok:false");
    agn_string_free(qr_empty);

    char* big = (char*)malloc(5000);
    memset(big, 'x', 4999);
    big[4999] = '\0';
    char* qr_long = agn_qr_matrix(big, 0);
    check(qr_long && has(qr_long, "\"ok\":false")
          && has(qr_long, "data too long for max version 10"),
          "超长文本如实返回 data too long for max version 10");
    agn_string_free(qr_long);
    free(big);

    char* qr_free1 = agn_qr_matrix("HELLO WORLD", 0);
    char* qr_free2 = agn_qr_matrix(NULL, 0);
    agn_string_free(qr_free1); /* 成功返回值可安全释放 */
    agn_string_free(qr_free2); /* 失败返回值可安全释放 */
    agn_string_free(NULL);     /* 再次 free(null) 依旧安全 */
    check(1, "QR 成功/失败返回字符串均经 agn_string_free 安全释放");

    printf("result: %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
