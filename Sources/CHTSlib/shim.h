#ifndef GB_CHTSLIB_SHIM_H
#define GB_CHTSLIB_SHIM_H

#include <htslib/hts.h>
#include <htslib/sam.h>
#include <htslib/hts_expr.h>
#include <htslib/faidx.h>
#include <htslib/bgzf.h>
#include <htslib/kstring.h>
#include <htslib/vcf.h>
#include <htslib/tbx.h>

/* htslib exposes record accessors as macros, which Swift cannot import.
   Wrap the ones we need as static inline functions. */

static inline const char *gb_qname(const bam1_t *b) { return bam_get_qname(b); }
static inline const uint32_t *gb_cigar(const bam1_t *b) { return bam_get_cigar(b); }
static inline const uint8_t *gb_seq(const bam1_t *b) { return bam_get_seq(b); }
static inline const uint8_t *gb_qual(const bam1_t *b) { return bam_get_qual(b); }
static inline uint32_t gb_n_cigar(const bam1_t *b) { return b->core.n_cigar; }
static inline int32_t gb_l_qseq(const bam1_t *b) { return b->core.l_qseq; }
static inline int gb_is_rev(const bam1_t *b) { return bam_is_rev(b); }
static inline int gb_is_mrev(const bam1_t *b) { return bam_is_mrev(b); }
static inline uint32_t gb_cigar_op(uint32_t c) { return bam_cigar_op(c); }
static inline uint32_t gb_cigar_oplen(uint32_t c) { return bam_cigar_oplen(c); }
static inline int gb_seqi(const uint8_t *s, int i) { return bam_seqi(s, i); }
static inline int64_t gb_bgzf_tell(BGZF *fp) { return bgzf_tell(fp); }

/* htsFile.fp is a union, so its bgzf member is only meaningful when the file is
   actually bgzf compressed. Everything else, CRAM included, must not touch it. */
static inline int gb_is_bgzf(const htsFile *fp) { return fp->is_bgzf != 0; }
static inline int gb_is_cram(const htsFile *fp) { return fp->format.format == cram; }
static inline int gb_is_bam(const htsFile *fp) { return fp->format.format == bam; }
static inline BGZF *gb_bgzf(htsFile *fp) { return fp->is_bgzf ? fp->fp.bgzf : NULL; }

/* hts_set_opt is variadic, so each option gets its own wrapper. */
static inline int gb_set_block_size(htsFile *fp, int size) {
    return hts_set_opt(fp, HTS_OPT_BLOCK_SIZE, size);
}
static inline int gb_set_cache_size(htsFile *fp, int bytes) {
    if (!fp->is_bgzf || fp->fp.bgzf == NULL) return -1;
    bgzf_set_cache_size(fp->fp.bgzf, bytes);
    return 0;
}
static inline int gb_cigar_type(uint32_t op) { return bam_cigar_type(op); }
static inline char gb_seq_base(const uint8_t *s, int i) { return seq_nt16_str[bam_seqi(s, i)]; }

/* Aux tag access. The type byte decides which accessor is valid, so it is
   exposed rather than guessed at from Swift. */
static inline uint8_t *gb_aux_get(const bam1_t *b, const char *tag) { return bam_aux_get(b, tag); }
static inline char gb_aux_type(const uint8_t *s) { return (char)*s; }

/* bcf_hdr_id2name and the unpack levels are macros. */
static inline const char *gb_bcf_contig(const bcf_hdr_t *h, int rid) { return bcf_hdr_id2name(h, rid); }
static inline int gb_bcf_contig_count(const bcf_hdr_t *h) { return h->n[BCF_DT_CTG]; }
static inline uint64_t gb_bcf_contig_length(const bcf_hdr_t *h, int rid) { return h->id[BCF_DT_CTG][rid].val->info[0]; }
static inline int gb_bcf_unpack_str(void) { return BCF_UN_STR; }
static inline int gb_bcf_dt_id(void) { return BCF_DT_ID; }
static inline const char *gb_bcf_filter_name(const bcf_hdr_t *h, int id) {
    return bcf_hdr_int2id(h, BCF_DT_ID, id);
}

#endif
