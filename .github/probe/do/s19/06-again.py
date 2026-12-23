wait('server-2019-ru'); m = clone('server-2019-ru', 'tools2').start(); m.ready(20); fresh(m)
m.run(ps('look'), 15); m.run(ps('build'), 15); m.run(ps('tools'), 90); pictures(m); m.stop()
