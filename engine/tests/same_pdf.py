"""Compare deux PDF produits par Ghostscript, en ignorant ce qui change à chaque exécution.

Usage : python3 engine/tests/same_pdf.py a.pdf b.pdf  (code 0 si identiques)

Les objets sont comparés un à un, flux décompressés. Sont neutralisés : identifiant du
document (/ID, uuid XMP, calculés à partir de l'heure), dates, commentaire « %%Invocation »
(il recopie les arguments de Ghostscript, dont le dossier de ressources -I) et positions
des objets dans le fichier (table et flux de références croisées), qui se décalent dès
que ce commentaire change de longueur. Tout le reste doit être identique.
"""

import re
import sys
import zlib

OBJ = re.compile(rb"(\d+) (\d+) obj\b")


def clean(data):
    data = re.sub(rb"/ID ?\[ ?<[0-9A-Fa-f]+> ?<[0-9A-Fa-f]+> ?\]", b"/ID[]", data)
    data = re.sub(rb"uuid:[0-9a-f-]+", b"uuid:", data)
    data = re.sub(rb"\(D:\d{14}[^)]*\)", b"(D:)", data)
    return re.sub(rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?(?:[+-]\d\d:\d\d|Z)?", b"DATE", data)


def objects(data):
    """Liste des objets (numéro, dictionnaire, contenu décompressé), hors références croisées."""
    result = []
    pos = 0
    while (m := OBJ.search(data, pos)) is not None:
        start = m.end()
        s = data.find(b"stream", start)
        e = data.find(b"endobj", start)
        if s != -1 and (e == -1 or s < e):
            head = data[start:s]
            body_start = s + len(b"stream")
            body_start += 2 if data[body_start : body_start + 2] == b"\r\n" else 1
            length = re.search(rb"/Length (\d+)(?! \d+ R)", head)
            if length:
                end = body_start + int(length.group(1))
            else:
                end = data.find(b"endstream", body_start)
            body = data[body_start:end]
            if b"/FlateDecode" in head:
                try:
                    body = zlib.decompress(body)
                except zlib.error:
                    pass
            e = data.find(b"endobj", end)
            if b"/XRef" not in head:
                result.append((m.group(1), clean(re.sub(rb"/Length \d+", b"/Length", head)), clean(body)))
        else:
            result.append((m.group(1), clean(data[start:e]), b""))
        pos = e + len(b"endobj")
    return result


def main():
    a, b = (open(p, "rb").read() for p in sys.argv[1:3])
    oa, ob = objects(a), objects(b)
    if len(oa) != len(ob):
        print(f"Nombre d'objets différent : {len(oa)} et {len(ob)}")
        return 1
    for x, y in zip(oa, ob):
        if x != y:
            print(f"Objet {x[0].decode()} différent :")
            print("  ", x[1][:120], x[2][:120])
            print("  ", y[1][:120], y[2][:120])
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
