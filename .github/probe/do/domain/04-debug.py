sys.stderr = sys.stdout
print('машины', list(vm.Machine.all), subprocess.run(['ss', '-tnp'], capture_output=True, text=True).stdout[-1500:])
m = vm.Machine.all.get('windows-10-setup')
for i in range(12):
    if m.hello.is_set(): break
    m.shot('photo'); time.sleep(.5)
    photo(m, f'debug-{i}')
    click(m, 687, 748); time.sleep(3); photo(m, f'debug-{i}-window'); time.sleep(60)
