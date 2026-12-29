#ifndef TINYDICTATE_CORE_H
#define TINYDICTATE_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct TdEngine TdEngine;
// Synchronous. Use a serial background queue. Free only after all calls finish.
// UTF-8 strings. Modes fa/en/auto. TTL 0 selects 90 seconds. Beam 1 or 4.
// Status 1 success, 0 failure, except where specified below.
TdEngine *td_engine_new(const char *models_dir,uint32_t threads,uint32_t beam,uint32_t idle_unload_secs);
void td_engine_free(TdEngine *e);
int32_t td_engine_configure(TdEngine *e,uint32_t threads,uint32_t beam,uint32_t idle_unload_secs);
int32_t td_engine_check_models(TdEngine *e,char *err_buf,size_t err_len);
int32_t td_engine_warm(TdEngine *e,const char *mode);
void td_engine_unload(TdEngine *e);
int32_t td_engine_is_loaded(const TdEngine *e);
int32_t td_engine_unload_if_idle(TdEngine *e); // 1 if this call unloaded
// Optional TSV: one term TAB replacement per line. Empty replacement = bias only.
// Start, configure, unload and transcribe close any earlier stream.
int32_t td_engine_stream_start(TdEngine *e,const char *mode,const char *rules_tsv);
// Mono 16 kHz Float32. Push returns 1 for text, 0 if unchanged, -1 on error.
// Release each returned string with td_string_free.
int32_t td_engine_stream_push(TdEngine *e,const float *pcm,size_t n,int32_t persian_cleanup,char **text_out);
void td_engine_stream_end(TdEngine *e);
int32_t td_engine_transcribe(TdEngine *e,const float *pcm,size_t n,const char *mode,uint32_t beam,
 const char *rules_tsv,int32_t persian_cleanup,char **text_out,char *lang_out,size_t lang_len,
 int32_t *transcribe_ms_out,char *err_buf,size_t err_len);
char *td_post_process(const char *input,const char *rules_tsv,int32_t persian_cleanup);
void td_string_free(char *s);
// Optional outputs point to 1 and 12 floats respectively. Range 0..1.
void td_audio_analyze_bands(const float *pcm,size_t n,float *level_out,float *bands12_out);
#ifdef __cplusplus
}
#endif
#endif
