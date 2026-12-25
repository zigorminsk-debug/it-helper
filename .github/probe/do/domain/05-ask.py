KEYS.update({"'": 'apostrophe', '[': 'bracket_left', ']': 'bracket_right', '`': 'grave_accent'})
SHIFT = {':': ';', '(': '9', ')': '0', '"': "'", '$': '4', '_': '-', '|': '\\', '&': '7', '>': '.', '<': ',', '{': '[', '}': ']', '?': '/', '%': '5', '+': '=', '*': '8', '!': '1', '@': '2', '#': '3'}
def type_in(m, text):
    for c in text:
        if c in SHIFT: tap(m, 'shift', KEYS.get(SHIFT[c], SHIFT[c]))
        else: tap(m, *(['shift'] if c.isupper() else []), KEYS.get(c, c.lower()))
def ask(m, command, seconds=15, name=''):
    tap(m, 'meta_l', 'r'); time.sleep(3); type_in(m, command + '\n'); time.sleep(seconds); photo(m, name)
ask(vm.Machine.all['windows-10-setup'], """powershell -noexit -c "(gwmi win32_bios).serialnumber; (new-object net.webclient).downloadstring('http://10.0.2.2:8000/windows-10-setup/job').length; 'ok'" """.strip(), 25, 'ask-1')
