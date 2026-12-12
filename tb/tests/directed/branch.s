addi x1,x0,1
beq x1,x1,target
sw x1,0(x0)
target: addi x2,x1,2
lw x0,1(x0)
