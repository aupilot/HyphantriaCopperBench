// Prints every occurrence in a Swift index store as one TSV line: file, line, column, roles,
// symbol kind, subkind, USR, name, then each relation as roles:USR. Used by
// scripts/sync-hyphantria.sh to find the Hyphantria code CopperBench reaches.
// The declarations below are from libIndexStore's C API (indexstore.h), which Xcode does not ship.
#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
typedef void *ix_error_t, *ix_t, *ix_unit_t, *ix_dep_t, *ix_record_t, *ix_occ_t, *ix_sym_t, *ix_rel_t;
typedef struct { const char *data; size_t length; } ix_str;
extern const char *indexstore_error_get_description(ix_error_t);
extern ix_t indexstore_store_create(const char *, ix_error_t *);
extern bool indexstore_store_units_apply_f(ix_t, unsigned, void *, bool (*)(void *, ix_str));
extern ix_unit_t indexstore_unit_reader_create(ix_t, const char *, ix_error_t *);
extern bool indexstore_unit_reader_dependencies_apply_f(ix_unit_t, void *, bool (*)(void *, ix_dep_t));
extern int indexstore_unit_dependency_get_kind(ix_dep_t);
extern ix_str indexstore_unit_dependency_get_filepath(ix_dep_t);
extern ix_str indexstore_unit_dependency_get_name(ix_dep_t);
extern ix_record_t indexstore_record_reader_create(ix_t, const char *, ix_error_t *);
extern bool indexstore_record_reader_occurrences_apply_f(ix_record_t, void *, bool (*)(void *, ix_occ_t));
extern ix_sym_t indexstore_occurrence_get_symbol(ix_occ_t);
extern uint64_t indexstore_occurrence_get_roles(ix_occ_t);
extern void indexstore_occurrence_get_line_col(ix_occ_t, unsigned *, unsigned *);
extern bool indexstore_occurrence_relations_apply_f(ix_occ_t, void *, bool (*)(void *, ix_rel_t));
extern int indexstore_symbol_get_kind(ix_sym_t);
extern int indexstore_symbol_get_subkind(ix_sym_t);
extern ix_str indexstore_symbol_get_usr(ix_sym_t);
extern ix_str indexstore_symbol_get_name(ix_sym_t);
extern uint64_t indexstore_symbol_relation_get_roles(ix_rel_t);
extern ix_sym_t indexstore_symbol_relation_get_symbol(ix_rel_t);

static ix_t store;
static char **seen; static int nseen;
static const char *curfile;
static bool rel(void *c, ix_rel_t r) {
  ix_str u = indexstore_symbol_get_usr(indexstore_symbol_relation_get_symbol(r));
  printf("\t%llu:%.*s", (unsigned long long)indexstore_symbol_relation_get_roles(r), (int)u.length, u.data);
  return true;
}
static bool occ(void *c, ix_occ_t o) {
  ix_sym_t s = indexstore_occurrence_get_symbol(o);
  unsigned line, col; indexstore_occurrence_get_line_col(o, &line, &col);
  ix_str u = indexstore_symbol_get_usr(s), n = indexstore_symbol_get_name(s);
  printf("%s\t%u\t%u\t%llu\t%d\t%d\t%.*s\t%.*s", curfile, line, col,
         (unsigned long long)indexstore_occurrence_get_roles(o), indexstore_symbol_get_kind(s),
         indexstore_symbol_get_subkind(s), (int)u.length, u.data, (int)n.length, n.data);
  indexstore_occurrence_relations_apply_f(o, 0, rel);
  printf("\n");
  return true;
}
static bool dep(void *c, ix_dep_t d) {
  if (indexstore_unit_dependency_get_kind(d) != 2) return true;  // records only
  ix_str nm = indexstore_unit_dependency_get_name(d), fp = indexstore_unit_dependency_get_filepath(d);
  char *name = strndup(nm.data, nm.length);
  for (int i = 0; i < nseen; i++) if (!strcmp(seen[i], name)) { free(name); return true; }
  seen = realloc(seen, sizeof(char *) * (nseen + 1)); seen[nseen++] = name;
  curfile = strndup(fp.data, fp.length);
  ix_error_t e = 0; ix_record_t r = indexstore_record_reader_create(store, name, &e);
  if (r) indexstore_record_reader_occurrences_apply_f(r, 0, occ);
  return true;
}
static bool unit(void *c, ix_str n) {
  char *name = strndup(n.data, n.length);
  ix_error_t e = 0; ix_unit_t u = indexstore_unit_reader_create(store, name, &e);
  if (u) indexstore_unit_reader_dependencies_apply_f(u, 0, dep);
  return true;
}
int main(int argc, char **argv) {
  ix_error_t e = 0; store = indexstore_store_create(argv[1], &e);
  if (!store) { fprintf(stderr, "%s\n", indexstore_error_get_description(e)); return 1; }
  indexstore_store_units_apply_f(store, 0, 0, unit);
  return 0;
}
