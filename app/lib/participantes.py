"""Depura la lista de participantes que escribe el resumen.

El resumen (Gemini) a veces agrega a alguien que no estuvo en la reunión: lo saca
de la memoria de Linnda o de un apodo ("Don Pepito" → "José Pérez", alguien de la memoria).
Aquí, sin IA, solo se queda quien tiene evidencia de haber estado:
  - habla en la transcripción (es una de las voces), o
  - estaba invitado en el calendario, o
  - lo nombran en la conversación ("¿tú eres Anthony?", "gracias, Tuti").
Los contactos conocidos del cliente (Linnda Conocimiento) NO cuentan como evidencia.
"""
from __future__ import annotations

import re
import unicodedata

_GENERICOS = re.compile(r"^(cliente|persona sin identificar|voz \d+|hablante \d*|desconocid[oa])\b", re.I)


def _n(s: str) -> str:
    return unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower()


def _nombre(p: str) -> str:
    """'Juan Pablo Pérez (Empresa) — rol' → 'Juan Pablo Pérez'."""
    return re.sub(r"\s*\(.*$", "", re.split(r"\s+[—–-]\s+", p, 1)[0]).strip()


def _palabra(t: str, texto: str) -> bool:
    return re.search(rf"(?<![a-z]){re.escape(t)}(?![a-z])", texto) is not None


# primeros nombres que suelen ir en pareja: "Juan" solo no prueba que estuvo "Juan Pablo"
_COMPUESTOS = {"juan", "maria", "ana", "jose", "luis", "carlos", "john", "jhon", "jorge", "miguel", "luz", "andres"}


def _abrevia(w: str, nombre: str) -> bool:
    """'Pau'→paula, 'Dani'→daniela, 'May'→mayra (no 'Pablito'→pablo: eso es un apodo)."""
    return len(w) >= 3 and nombre.startswith(w)


def _con_evidencia(nombre: str, voces: str, invitados: str, conversacion: str, palabras: set[str]) -> bool:
    voces_tok = set(re.findall(r"[a-z]+", voces))
    for alt in re.split(r"\s*/\s*", nombre):  # "Hugo / Tuti"
        toks = [t for t in re.findall(r"[a-z]+", _n(alt)) if len(t) >= 3]
        if not toks:
            continue
        # voces e invitados: basta con un nombre o apellido (las voces a veces son el
        # usuario del correo, p. ej. "Francimunoz" para Francisco Muñoz, o un diminutivo)
        if any(t in voces or t in invitados for t in toks if len(t) >= 4) or toks[0] in voces or toks[0] in invitados:
            return True
        if any(_abrevia(v, toks[0]) for v in voces_tok):
            return True
        # conversación: nombre completo, apellido, o el nombre de pila (o su diminutivo).
        # Si el nombre de pila es compuesto ("Juan Pablo …"), hacen falta los dos.
        if _palabra(" ".join(toks), conversacion) or (len(toks) >= 2 and _palabra(toks[-1], conversacion)):
            return True
        if len(toks) >= 3 and toks[0] in _COMPUESTOS:
            if _palabra(" ".join(toks[:2]), conversacion):
                return True
        elif any(_abrevia(w, toks[0]) for w in palabras):
            return True
    return False


def depurar(analisis: dict, dialogo: str, asistentes: list[str], dueno: str = "José", log=print) -> list[str]:
    """Quita de analisis["participantes"] a quien no tiene evidencia de haber estado.
    Devuelve los nombres quitados."""
    parts = analisis.get("participantes") or []
    if not isinstance(parts, list) or not dialogo:
        return []
    voces, frases = set(), []
    for m in re.finditer(r"^\[[\d:]+\] ([^:\n]+): ?(.*)$", dialogo, re.M):
        voces.add(_n(m.group(1)))
        frases.append(m.group(2))
    voces_txt = " | ".join(voces)
    conversacion = _n("\n".join(frases) if frases else dialogo)
    palabras = set(re.findall(r"[a-z]+", conversacion))
    invitados = _n(" | ".join(a for a in asistentes if "contacto conocido" not in a))
    dueno_n = _n(dueno)
    quedan, quitados = [], []
    for p in parts:
        nom = _nombre(str(p))
        nn = _n(nom)
        if _GENERICOS.match(nn):
            quitados.append(str(p))
        elif (nn.split() or [""])[0].startswith((dueno_n.split() or ["\0"])[0]) or nn == "yo" or \
                _con_evidencia(nom, voces_txt, invitados, conversacion, palabras):
            quedan.append(p)
        else:
            quitados.append(str(p))
    if quitados:
        analisis["participantes"] = quedan
        log(f"  participantes sin evidencia (no hablan, no invitados, no nombrados), quitados: {'; '.join(quitados)}")
    return quitados
