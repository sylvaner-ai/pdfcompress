// Compresse chaque PDF indiqué via l'interface C du moteur, avec le niveau demandé.
// Sert à comparer les résultats de deux versions de Ghostscript (scripts/compare-ghostscript.sh).
// Usage : compress_all niveau(0-2) dossier-ressources-gs|- fichier.pdf…
// Affiche d'abord la version de Ghostscript utilisée.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "pdfcompress.h"

int main(int argc, char **argv) {
    char *version = pc_engine_version();
    printf("Ghostscript %s\n", version ? version : "inconnu");
    pc_string_free(version);
    if (argc < 3) {
        fprintf(stderr, "usage : %s niveau dossier-ressources|- fichier.pdf…\n", argv[0]);
        return 2;
    }
    PCSettings settings = {(uint32_t)atoi(argv[1]), 0, 0};
    const char *resources = strcmp(argv[2], "-") == 0 ? NULL : argv[2];
    int failures = 0;
    for (int i = 3; i < argc; i++) {
        PCOutcome out = pc_compress_in_place(argv[i], settings, resources);
        if (out.status != PCStatusOK) {
            fprintf(stderr, "%s : échec : %s\n", argv[i], out.message ? out.message : "inconnu");
            pc_string_free(out.message);
            failures++;
        } else {
            printf("%s : %llu -> %llu octets, remplacé : %s\n", argv[i], (unsigned long long)out.original_size,
                   (unsigned long long)out.new_size, out.replaced ? "oui" : "non");
        }
    }
    return failures ? 1 : 0;
}
