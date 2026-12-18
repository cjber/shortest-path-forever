"""Independent reference walks over one large navmesh, spread across processes."""

import multiprocessing
from contextlib import contextmanager

_call = None


def _run(args):
    return _call(*args)


@contextmanager
def workers(jobs, call):
    """Yield a function that maps call over argument tuples, results in order. Workers fork after call is bound, so they
    share the navmesh it holds instead of receiving a copy."""
    global _call
    _call = call
    try:
        if jobs == 1:
            yield lambda items: map(_run, items)
        else:
            with multiprocessing.get_context("fork").Pool(jobs) as pool:
                yield lambda items: pool.imap(_run, items)
    finally:
        _call = None
