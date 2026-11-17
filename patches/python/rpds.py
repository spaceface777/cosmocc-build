"""Pure-Python stand-in for rpds-py, which is written in Rust.

The bundled interpreter can't load extension modules, and nothing in it compiles Rust. jsonschema
and referencing use rpds for persistent collections. This module gives the same API with
copy-on-write wrappers around dict, frozenset and tuple: every update copies, so updates are O(n)
where rpds is O(log n). jsonschema and referencing hold small collections (one registry of schema
resources), so the cost doesn't show. rpds-py's own test suite passes against this module.
"""

from collections import abc

__all__ = ["HashTrieMap", "HashTrieSet", "List", "Queue", "Stack"]


def _pairs(value):
    return value.items() if isinstance(value, abc.Mapping) else value


class _View:
    """The set operations that rpds's views have in addition to the ABCs'."""

    __slots__ = ()

    def intersection(self, *others):
        return set(self).intersection(*others)

    def union(self, *others):
        return set(self).union(*others)

    def __and__(self, other):
        if not isinstance(other, abc.Iterable):
            return NotImplemented
        return set(self) & set(other)

    __rand__ = __and__

    def __or__(self, other):
        if not isinstance(other, abc.Iterable):
            return NotImplemented
        return set(self) | set(other)

    __ror__ = __or__


class _KeysView(_View, abc.KeysView):
    __slots__ = ()

    def __repr__(self):
        return f"keys_view({{{', '.join(map(repr, self))}}})"


class _ValuesView(abc.ValuesView):
    __slots__ = ()

    def __repr__(self):
        return f"values_view([{', '.join(map(repr, self))}])"


class _ItemsView(_View, abc.ItemsView):
    __slots__ = ()

    def __contains__(self, item):
        return isinstance(item, tuple) and super().__contains__(item)

    def __and__(self, other):
        if not isinstance(other, abc.Iterable):
            return NotImplemented
        return {item for item in other if item in self}

    __rand__ = __and__

    def intersection(self, *others):
        result = set(self)
        for other in others:
            result &= self & other
        return result

    def __repr__(self):
        return f"items_view([{', '.join(map(repr, self))}])"


class HashTrieMap(abc.Mapping):
    """An immutable mapping. insert, remove, discard and update return new maps."""

    __slots__ = ("_d",)

    def __init__(self, value=(), **kwds):
        d = dict(_pairs(value))
        d.update(kwds)
        object.__setattr__(self, "_d", d)

    @classmethod
    def _wrap(cls, d):
        new = cls.__new__(cls)
        object.__setattr__(new, "_d", d)
        return new

    def __setattr__(self, name, value):
        raise AttributeError(f"{type(self).__name__} is immutable")

    def __getitem__(self, key):
        return self._d[key]

    def __iter__(self):
        return iter(self._d)

    def __len__(self):
        return len(self._d)

    def __contains__(self, key):
        return key in self._d

    def keys(self):
        return _KeysView(self)

    def values(self):
        return _ValuesView(self)

    def items(self):
        return _ItemsView(self)

    def __eq__(self, other):
        if isinstance(other, HashTrieMap):
            return self._d == other._d
        if isinstance(other, abc.Mapping):
            return self._d == dict(other.items())
        return NotImplemented

    def __hash__(self):
        result = 0
        for key, value in self._d.items():
            try:
                result ^= hash((key, value))
            except Exception as error:
                raise TypeError(f"Unhashable type in HashTrieMap of key {key!r}: {error}") from error
        return hash((len(self._d), result))

    def __repr__(self):
        return f"{type(self).__name__}({self._d!r})"

    def __reduce__(self):
        return type(self), (self._d,)

    def insert(self, key, value):
        d = dict(self._d)
        d[key] = value
        return self._wrap(d)

    def remove(self, key):
        d = dict(self._d)
        del d[key]
        return self._wrap(d)

    def discard(self, key):
        if key not in self._d:
            return self
        return self.remove(key)

    def update(self, *args):
        if not args:
            return self
        d = dict(self._d)
        for arg in args:
            d.update(_pairs(arg))
        return self._wrap(d)

    @classmethod
    def convert(cls, value):
        return value if isinstance(value, cls) else cls(value)

    @classmethod
    def fromkeys(cls, keys, value=None):
        return cls._wrap(dict.fromkeys(keys, value))


class HashTrieSet(abc.Set):
    """An immutable set. insert, remove, discard and update return new sets."""

    __slots__ = ("_s",)

    def __init__(self, value=()):
        object.__setattr__(self, "_s", frozenset(value))

    @classmethod
    def _from_iterable(cls, iterable):
        return cls(iterable)

    def __setattr__(self, name, value):
        raise AttributeError(f"{type(self).__name__} is immutable")

    def __contains__(self, value):
        return value in self._s

    def __iter__(self):
        return iter(self._s)

    def __len__(self):
        return len(self._s)

    def __hash__(self):
        return hash(self._s)

    def __repr__(self):
        return f"{type(self).__name__}({{{', '.join(map(repr, self._s))}}})"

    def __reduce__(self):
        return type(self), (tuple(self._s),)

    def insert(self, value):
        return type(self)(self._s | {value})

    def remove(self, value):
        if value not in self._s:
            raise KeyError(value)
        return type(self)(self._s - {value})

    def discard(self, value):
        return self.remove(value) if value in self._s else self

    def update(self, *iterables):
        return type(self)(self._s.union(*iterables))

    def union(self, *others):
        return type(self)(self._s.union(*others))

    def intersection(self, *others):
        return type(self)(self._s.intersection(*others))

    def difference(self, *others):
        return type(self)(self._s.difference(*others))

    def symmetric_difference(self, other):
        return type(self)(self._s.symmetric_difference(other))


class _Sequence:
    """Common parts of List, Queue and Stack, which keep their items in a tuple."""

    __slots__ = ("_t",)

    def __init__(self, value=(), *more):
        object.__setattr__(self, "_t", (value, *more) if more else tuple(value))

    @classmethod
    def _wrap(cls, t):
        new = cls.__new__(cls)
        object.__setattr__(new, "_t", t)
        return new

    def __class_getitem__(cls, item):
        from types import GenericAlias

        return GenericAlias(cls, item)

    def __setattr__(self, name, value):
        raise AttributeError(f"{type(self).__name__} is immutable")

    def __iter__(self):
        return iter(self._t)

    def __len__(self):
        return len(self._t)

    def __eq__(self, other):
        if type(other) is not type(self):
            return NotImplemented
        return self._t == other._t

    def __hash__(self):
        return hash((type(self).__name__, self._t))

    def __repr__(self):
        return f"{type(self).__name__}({list(self)!r})"

    def __reduce__(self):
        return type(self), (self._t,)


class List(_Sequence):
    """An immutable singly linked list: push_front, first, rest and drop_first."""

    __slots__ = ()

    @property
    def first(self):
        if not self._t:
            raise IndexError("empty list has no first element")
        return self._t[0]

    @property
    def rest(self):
        return self._wrap(self._t[1:])

    def push_front(self, value):
        return self._wrap((value, *self._t))

    def drop_first(self):
        if not self._t:
            raise IndexError("empty list has no first element")
        return self._wrap(self._t[1:])

    def __reversed__(self):
        return self._wrap(self._t[::-1])


class Queue(_Sequence):
    """An immutable FIFO queue: enqueue at the back, peek and dequeue at the front."""

    __slots__ = ()

    def enqueue(self, value):
        return self._wrap((*self._t, value))

    def dequeue(self):
        if not self._t:
            raise IndexError("dequeued an empty queue")
        return self._wrap(self._t[1:])

    def peek(self):
        if not self._t:
            raise IndexError("peeked an empty queue")
        return self._t[0]

    @property
    def is_empty(self):
        return not self._t


class Stack(_Sequence):
    """An immutable LIFO stack. It iterates from the top."""

    __slots__ = ()

    def __iter__(self):
        return reversed(self._t)

    def __repr__(self):
        return f"{type(self).__name__}({list(self._t)!r})"

    def push(self, value):
        return self._wrap((*self._t, value))

    def pop(self):
        if not self._t:
            raise IndexError("popped an empty stack")
        return self._wrap(self._t[:-1])

    def peek(self):
        if not self._t:
            raise IndexError("peeked an empty stack")
        return self._t[-1]
