"""Thin ctypes wrapper over the system libhunspell (the same C library the Swift app would link)."""
import ctypes, os

_LIB = ctypes.CDLL("/opt/homebrew/opt/hunspell/lib/libhunspell-1.7.dylib")
_LIB.Hunspell_create.restype = ctypes.c_void_p
_LIB.Hunspell_create.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
_LIB.Hunspell_spell.restype = ctypes.c_int
_LIB.Hunspell_spell.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
_LIB.Hunspell_suggest.restype = ctypes.c_int
_LIB.Hunspell_suggest.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.POINTER(ctypes.c_char_p)), ctypes.c_char_p]
_LIB.Hunspell_free_list.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.POINTER(ctypes.c_char_p)), ctypes.c_int]
_LIB.Hunspell_add.argtypes = [ctypes.c_void_p, ctypes.c_char_p]

DICT_DIR = os.path.join(os.path.dirname(__file__), "..", "data", "dict")


class Hunspell:
    def __init__(self, name):
        aff = os.path.join(DICT_DIR, name + ".aff").encode()
        dic = os.path.join(DICT_DIR, name + ".dic").encode()
        self.h = _LIB.Hunspell_create(aff, dic)
        self.name = name
        self._cache = {}

    def spell(self, word: str) -> bool:
        r = self._cache.get(word)
        if r is None:
            r = bool(_LIB.Hunspell_spell(self.h, word.encode("utf-8")))
            self._cache[word] = r
        return r

    def suggest(self, word: str):
        lst = ctypes.POINTER(ctypes.c_char_p)()
        n = _LIB.Hunspell_suggest(self.h, ctypes.byref(lst), word.encode("utf-8"))
        out = [lst[i].decode("utf-8") for i in range(n)]
        _LIB.Hunspell_free_list(self.h, ctypes.byref(lst), n)
        return out
