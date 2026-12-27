function numcraft:lab/state_sync
execute if score @s numcraft.plot matches 0.. run return run function numcraft:lab/home
function numcraft:lab/enter
execute unless entity @s[tag=numcraft.in_lab] run return fail
execute unless score #next_plot numcraft.var matches 0.. run scoreboard players set #next_plot numcraft.var 0
scoreboard players operation @s numcraft.plot = #next_plot numcraft.var
scoreboard players add #next_plot numcraft.var 1
function numcraft:lab/state_save
# lab/plot_try marks the plot later: its chunks are not loaded yet
tag @s add numcraft.plot_pending
function numcraft:lab/plot_args
function numcraft:lab/plot_tp with storage numcraft:lab plot
return 1
