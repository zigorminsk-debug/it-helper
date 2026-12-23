wait('server-2022-ru')
dc = clone('server-2022-ru', 'dc', net='main').start(); dc.ready(15); fresh(dc)
dc.run(script('domain', 'dc-make'), 40, restart=True); photo(dc, 'dc-made')
dc.run(script('domain', 'dc-fresh'), 40); photo(dc, 'dc-fresh')
wait('windows-10')
pc = clone('windows-10', 'pc', net='next').start(); pc.ready(15); fresh(pc)
pc.run(script('domain', 'pc-join'), 20, restart=True); photo(pc, 'pc-joined')
pc.run(script('domain', 'pc-fresh'), 40); photo(pc, 'pc-fresh')
domain = True
