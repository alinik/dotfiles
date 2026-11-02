complete -c impersonate -f
complete -c impersonate -s h -l help -d 'Show usage'
complete -c impersonate -n '__fish_is_first_arg' -a '(__fish_complete_users)' -d 'Target user'
