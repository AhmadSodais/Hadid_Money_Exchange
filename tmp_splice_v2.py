p = 'lib/presentation/pages/settings_page.dart'
t = open(p, 'rb').read().decode('utf-8').replace('\r\n', '\n')
n = open('tmp_dialog_v2.txt', encoding='utf-8').read()
a = t.index('class _CapitalDialogState')
b = t.index('// -------------------------------------------------------------- currencies')
t = t[:a] + n + t[b:]
t = t.replace("import '../../core/utils/formatters.dart';\n", "", 1)
open(p, 'wb').write(t.replace('\n', '\r\n').encode('utf-8'))
