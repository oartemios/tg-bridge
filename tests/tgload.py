"""Загрузка bin/tg как модуля для проверок (у файла нет расширения .py)."""
import importlib.machinery
import importlib.util


def load():
    loader = importlib.machinery.SourceFileLoader("tg", "bin/tg")
    spec = importlib.util.spec_from_loader("tg", loader)
    m = importlib.util.module_from_spec(spec)
    loader.exec_module(m)
    return m
