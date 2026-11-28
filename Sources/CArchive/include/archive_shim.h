// Declarations for the parts of the system libarchive (/usr/lib/libarchive.2.dylib) FileOps uses.
// The macOS SDK ships libarchive.tbd but no headers; these match libarchive's public API (BSD-2).
#ifndef FILEOPS_ARCHIVE_SHIM_H
#define FILEOPS_ARCHIVE_SHIM_H
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
#include <time.h>

struct archive;
struct archive_entry;

#define ARCHIVE_EOF    1
#define ARCHIVE_OK     0
#define ARCHIVE_WARN (-20)
#define ARCHIVE_FATAL (-30)

#define AE_IFREG  0100000
#define AE_IFLNK  0120000
#define AE_IFDIR  0040000

struct archive *archive_read_new(void);
int archive_read_support_filter_all(struct archive *);
int archive_read_support_format_all(struct archive *);
int archive_read_open_filename(struct archive *, const char *filename, size_t block_size);
int archive_read_next_header(struct archive *, struct archive_entry **);
ssize_t archive_read_data(struct archive *, void *, size_t);
int archive_read_data_skip(struct archive *);
int archive_read_close(struct archive *);
int archive_read_free(struct archive *);
int archive_read_add_passphrase(struct archive *, const char *);

struct archive *archive_write_new(void);
int archive_write_set_format_zip(struct archive *);
int archive_write_set_format_pax_restricted(struct archive *);
int archive_write_set_format_raw(struct archive *);
int archive_write_add_filter_gzip(struct archive *);
int archive_write_add_filter_none(struct archive *);
int archive_write_set_options(struct archive *, const char *opts);
int archive_write_open_filename(struct archive *, const char *file);
int archive_write_header(struct archive *, struct archive_entry *);
ssize_t archive_write_data(struct archive *, const void *, size_t);
int archive_write_close(struct archive *);
int archive_write_free(struct archive *);

const char *archive_error_string(struct archive *);
int archive_format(struct archive *);

struct archive_entry *archive_entry_new(void);
void archive_entry_free(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_pathname_utf8(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);
void archive_entry_set_pathname(struct archive_entry *, const char *);
void archive_entry_set_size(struct archive_entry *, int64_t);
void archive_entry_set_filetype(struct archive_entry *, unsigned int);
void archive_entry_set_perm(struct archive_entry *, mode_t);
void archive_entry_set_mtime(struct archive_entry *, time_t, long);
#endif
