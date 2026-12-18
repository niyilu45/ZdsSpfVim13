" Loaded after the bundled plugins. Avoid building the entire snippet cache
" on the first keystroke: NeoSnippet also initializes itself on Ctrl-K.
if get(g:, 'spf13_legacy_neocomplete_disabled', 0) && exists('#neosnippet#InsertEnter')
    runtime autoload/neosnippet.vim
    autocmd! neosnippet InsertEnter
endif

" Old saved views can restore the Python 2 completion function on BufWinEnter.
" MSYS Vim may load an incompatible native Python DLL even with +python3/dyn.
function! s:PythonCompletion() abort
    if &l:filetype ==# 'python' && &l:omnifunc =~# '^python3\?complete#Complete$'
        if has('win32unix') || (!has('python3') && !has('python'))
            setlocal omnifunc=syntaxcomplete#Complete
        elseif has('python3')
            setlocal omnifunc=python3complete#Complete
        endif
    endif
endfunction

augroup spf13_python_completion
    autocmd!
    autocmd FileType python call <SID>PythonCompletion()
    autocmd BufWinEnter * call <SID>PythonCompletion()
augroup END

" Leave :SyntasticCheck available on older Vim builds without background jobs.
if !has('patch-8.0.0902') || !has('job') || !exists('g:SyntasticLoclist')
    finish
endif
let s:compiler = expand('~/.vim/bundle/syntastic/syntax_checkers/python/compile.py')
let s:candidates = exists('g:syntastic_python_python_exec') ? [g:syntastic_python_python_exec] : ['python', 'python3']
for s:exe in s:candidates
    let s:python = exepath(s:exe)
    if !empty(s:python) && fnamemodify(s:python, ':h:t') !=? 'WindowsApps'
        let g:syntastic_python_python_exec = s:python
        break
    endif
    let s:python = ''
endfor
if empty(s:python) || !filereadable(s:compiler)
    finish
endif

" Reuse the bundled byte-aware compiler and Syntastic's usual signs.
" Only a SyntaxError produces a line: filename:line:column: message.
function! s:PythonDiagnostic(buf, tick, channel, line) abort
    if !bufloaded(a:buf) || getbufvar(a:buf, 'changedtick') != a:tick
        return
    endif
    let m = matchlist(a:line, ':\(\d\+\):\(\d\+\|None\): \(.*\)$')
    if empty(m)
        return
    endif
    let errors = g:SyntasticLoclist.New([{'bufnr': a:buf, 'valid': 1, 'type': 'E',
                \ 'lnum': str2nr(m[1]), 'col': str2nr(m[2]), 'text': m[3]}])
    call errors.setOwner(a:buf)
    call errors.setName('python (python)')
    call errors.deploy()
    if bufnr('') == a:buf
        call g:SyntasticNotifiers.Instance().refresh(errors)
        redrawstatus
    endif
endfunction

function! s:CheckPython() abort
    if &l:filetype !=# 'python' || &l:buftype !=# '' || &diff || &previewwindow
                \ || get(b:, 'syntastic_skip_checks', 0) || !get(g:, 'spf13_python_async_check', 1)
                \ || !filereadable(expand('%:p')) || expand('%:e') =~? g:syntastic_ignore_extensions
                \ || get(b:, 'syntastic_mode', '') ==# 'passive'
                \ || g:SyntasticModeMap.Instance().isPassive()
                \ || g:SyntasticModeMap.Instance().doAutoChecking(bufnr(''))
        return
    endif
    for pattern in g:syntastic_ignore_files
        if expand('%:p') =~# pattern
            return
        endif
    endfor
    if !g:SyntasticLoclist.current().isEmpty()
        call SyntasticReset()
    endif
    if exists('b:spf13_python_job') && job_status(b:spf13_python_job) ==# 'run'
        call job_stop(b:spf13_python_job)
    endif
    let b:spf13_python_job = job_start([s:python, '-S', s:compiler, expand('%:p')], {
                \ 'in_io': 'null', 'env': {'PYTHONIOENCODING': 'utf-8'},
                \ 'out_cb': function('<SID>PythonDiagnostic', [bufnr(''), b:changedtick])})
endfunction

augroup spf13_python_check
    autocmd!
    autocmd BufWritePost * call <SID>CheckPython()
augroup END
